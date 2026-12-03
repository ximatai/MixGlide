// Optional, independently authored local acceptance fixture. Never started by AppMixer.
import SwiftUI
import AVFoundation
final class Tone: ObservableObject {
    @Published var playing=false
    @Published var error=""
    let engine=AVAudioEngine()
    var source:AVAudioSourceNode?
    let frequency:Double=(Bundle.main.bundleIdentifier?.hasSuffix("b") == true) ? 660:440
    func toggle() {
        if playing { engine.stop(); playing=false; return }
        do {
            if source == nil {
                let format=engine.outputNode.inputFormat(forBus:0)
                guard format.sampleRate>0,format.channelCount>0 else { return }
                var phase=0.0
                let step=2*Double.pi*frequency/format.sampleRate
                let node=AVAudioSourceNode(format:AVAudioFormat(standardFormatWithSampleRate:format.sampleRate,channels:2)!) { _,_,frames,list in
                    let buffers=UnsafeMutableAudioBufferListPointer(list)
                    for f in 0..<Int(frames) {
                        let sample=Float(sin(phase)*0.025); phase += step; if phase>2*Double.pi { phase -= 2*Double.pi }
                        for buffer in buffers { if let data=buffer.mData { data.assumingMemoryBound(to:Float.self)[f]=sample } }
                    }
                    return noErr
                }
                engine.attach(node); engine.connect(node,to:engine.mainMixerNode,format:AVAudioFormat(standardFormatWithSampleRate:format.sampleRate,channels:2)!)
                source=node
            }
            try engine.start(); playing=true
        } catch { self.error=error.localizedDescription }
    }
    deinit { engine.stop() }
}
@main struct ToneApp:App {
    @StateObject var tone=Tone()
    var body:some Scene {
        WindowGroup {
            VStack(spacing:16) {
                Text(Bundle.main.object(forInfoDictionaryKey:"CFBundleName") as? String ?? "Tone").font(.title2)
                Text("本地合成音源 · \(Int(tone.frequency)) Hz · 低振幅")
                Button(tone.playing ? "停止":"播放") { tone.toggle() }.keyboardShortcut(.space,modifiers:[])
                Text(tone.error).foregroundStyle(.red)
            }.padding(30).frame(width:330,height:190)
        }
    }
}
