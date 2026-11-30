import AppKit
import AVFoundation
import ScreenCaptureKit
import MurmurCore

/// Audio-only ScreenCaptureKit output. No screen frames are requested or stored.
final class SystemAudio: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "com.steph.murmur.meeting-system-audio")
    private let lock = NSLock()
    private var pending: [Float] = []
    var onAvailable: (@Sendable () -> Void)?
    func takeSamples() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let output = pending; pending = []; return output
    }
    var onFailure: (@Sendable (String) -> Void)?
    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw DictationError.message("No display is available for call audio capture.") }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true; config.excludesCurrentProcessAudio = true
        config.sampleRate = 16_000; config.channelCount = 1
        config.width = 2; config.height = 2; config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false
        let next = SCStream(filter: filter, configuration: config, delegate: self)
        try next.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        stream = next
        do { try await next.startCapture() } catch { stream = nil; throw error }
    }
    func stop() async {
        let current = stream; stream = nil
        try? await current?.stopCapture()
        queue.sync {}
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onFailure?("Call audio stopped: \(error.localizedDescription). The transcript captured so far is saved.")
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, buffer.isValid,
              let description = buffer.formatDescription,
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              format.mSampleRate == 16_000, format.mChannelsPerFrame == 1,
              format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 else { return }
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        defer { list.unsafeMutablePointer.deallocate() }
        var block: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(buffer, bufferListSizeNeededOut: nil,
            bufferListOut: list.unsafeMutablePointer, bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: &block)
        guard status == noErr, let first = list.first, let data = first.mData else { return }
        let values = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(first.mDataByteSize) / 4))
        lock.lock(); pending.append(contentsOf: values); lock.unlock()
        onAvailable?()
    }
}
