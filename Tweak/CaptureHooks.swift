//
//  CaptureHooks.swift
//  CamGhost
//
//  Hook 1: AVCaptureVideoDataOutput  -> thay frame gửi đi trong cuộc gọi video
//          (Zalo, WhatsApp, Messenger, Telegram, Zoom, Google Meet, app eKYC custom...)
//  Hook 2: AVCapturePhoto  fileDataRepresentation -> thay ảnh chụp eKYC
//
//  Vì sao hook 3 chỗ cho video output: app thường setSampleBufferDelegate TRƯỚC khi
//  dylib kịp nạp (dylib vào sau 0.4s), nên chỉ hook setSampleBufferDelegate là trượt.
//  Bắt thêm addOutput: và startRunning để quét lại delegate đang có.
//

import Foundation
import AVFoundation
import CoreMedia
import ObjectiveC

typealias SetSampleBufferDelegateFn = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Void
typealias DidOutputSampleBufferFn = @convention(c) (AnyObject, Selector, AnyObject, CMSampleBuffer, AnyObject) -> Void
typealias FileDataRepresentationFn = @convention(c) (AnyObject, Selector) -> AnyObject?
typealias AddOutputFn = @convention(c) (AnyObject, Selector, AnyObject) -> Void
typealias VoidFn = @convention(c) (AnyObject, Selector) -> Void

// MARK: - Quét delegate của video output

/// Hook class của delegate đang gắn vào một output (nếu có)
private func camghost_hookDelegate(of output: AnyObject) {
    guard let video = output as? AVCaptureVideoDataOutput else { return }
    guard let delegate = video.sampleBufferDelegate else { return }
    VideoOutputHooks.hook(delegate: delegate as AnyObject)
}

// MARK: - Video data output

private func camghost_setSampleBufferDelegate(_ obj: AnyObject,
                                              _ cmd: Selector,
                                              _ delegate: AnyObject?,
                                              _ queue: AnyObject?) {
    if let orig = HookRegistry.shared.originalIMP(for: obj, selector: cmd) {
        unsafeBitCast(orig, to: SetSampleBufferDelegateFn.self)(obj, cmd, delegate, queue)
    }
    if let d = delegate {
        VideoOutputHooks.hook(delegate: d)
    }
}

private func camghost_addOutput(_ obj: AnyObject, _ cmd: Selector, _ output: AnyObject) {
    if let orig = HookRegistry.shared.originalIMP(for: obj, selector: cmd) {
        unsafeBitCast(orig, to: AddOutputFn.self)(obj, cmd, output)
    }
    camghost_hookDelegate(of: output)
}

private func camghost_startRunning(_ obj: AnyObject, _ cmd: Selector) {
    if let orig = HookRegistry.shared.originalIMP(for: obj, selector: cmd) {
        unsafeBitCast(orig, to: VoidFn.self)(obj, cmd)
    }
    // chốt hạ: session đã cấu hình xong -> quét toàn bộ output hiện có
    if let session = obj as? AVCaptureSession {
        for output in session.outputs {
            camghost_hookDelegate(of: output)
        }
    }
}

private func camghost_didOutputSampleBuffer(_ obj: AnyObject,
                                            _ cmd: Selector,
                                            _ output: AnyObject,
                                            _ sampleBuffer: CMSampleBuffer,
                                            _ connection: AnyObject) {
    var outBuffer = sampleBuffer
    let config = ConfigStore.shared.config
    if config.enabled, config.applyToVideoOutput, config.allowsCurrentBundle() {
        if let replaced = CaptureUtils.processSampleBuffer(sampleBuffer) {
            outBuffer = replaced
        }
    }
    if let orig = HookRegistry.shared.originalIMP(for: obj, selector: cmd) {
        unsafeBitCast(orig, to: DidOutputSampleBufferFn.self)(obj, cmd, output, outBuffer, connection)
    }
}

public enum VideoOutputHooks {

    public static func install() {
        // 1) app set delegate sau khi dylib đã nạp
        _ = HookRegistry.shared.hook(AVCaptureVideoDataOutput.self,
                                     selector: NSSelectorFromString("setSampleBufferDelegate:queue:"),
                                     replacement: asIMP(camghost_setSampleBufferDelegate as SetSampleBufferDelegateFn))

        // 2) app add output (delegate có thể đã set trước đó)
        _ = HookRegistry.shared.hook(AVCaptureSession.self,
                                     selector: NSSelectorFromString("addOutput:"),
                                     replacement: asIMP(camghost_addOutput as AddOutputFn))

        // 3) chốt hạ lúc session bắt đầu chạy
        _ = HookRegistry.shared.hook(AVCaptureSession.self,
                                     selector: NSSelectorFromString("startRunning"),
                                     replacement: asIMP(camghost_startRunning as VoidFn))
    }

    static func hook(delegate: AnyObject) {
        let sel = NSSelectorFromString("captureOutput:didOutputSampleBuffer:fromConnection:")
        guard let cls = object_getClass(delegate) else { return }
        guard HookRegistry.owner(of: cls, selector: sel) != nil else { return }
        _ = HookRegistry.shared.hook(cls,
                                     selector: sel,
                                     replacement: asIMP(camghost_didOutputSampleBuffer as DidOutputSampleBufferFn))
    }
}

// MARK: - Photo output

private func camghost_fileDataRepresentation(_ obj: AnyObject, _ cmd: Selector) -> AnyObject? {
    let config = ConfigStore.shared.config
    if config.enabled, config.applyToPhotoOutput, config.allowsCurrentBundle() {
        if let data = CaptureUtils.fakeJPEGData()
            ?? CaptureUtils.fakeImageForPhotoOrVideo()?.jpegData(compressionQuality: 0.92) {
            return data as AnyObject
        }
    }
    guard let orig = HookRegistry.shared.originalIMP(for: obj, selector: cmd) else { return nil }
    return unsafeBitCast(orig, to: FileDataRepresentationFn.self)(obj, cmd)
}

public enum PhotoOutputHooks {

    public static func install() {
        _ = HookRegistry.shared.hook(AVCapturePhoto.self,
                                     selector: NSSelectorFromString("fileDataRepresentation"),
                                     replacement: asIMP(camghost_fileDataRepresentation as FileDataRepresentationFn))
    }
}
