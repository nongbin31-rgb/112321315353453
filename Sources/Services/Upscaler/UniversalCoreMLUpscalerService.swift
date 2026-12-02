import Accelerate
import CoreGraphics
import CoreML
import Darwin
import Foundation
import UIKit

public enum UniversalCoreMLUpscalerError: LocalizedError {
    case modelNotInstalled(String)
    case imageTooSmall(width: Int, height: Int)
    case decodeFailed
    case memoryAllocationFailed
    case inferenceFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .modelNotInstalled(name):
            return "旗舰模型「\(name)」尚未下载，请在画质增强设置中打开「旗舰模型商店」一键下载"
        case let .imageTooSmall(w, h):
            return "图片尺寸过小 (\(w)×\(h))，旗舰 AI 超分要求最小边 ≥ 16px"
        case .decodeFailed:
            return "位图预解码失败"
        case .memoryAllocationFailed:
            return "设备可用内存不足，无法分配超分位图缓冲区"
        case let .inferenceFailed(msg):
            return "旗舰 CoreML 推理失败：\(msg)"
        }
    }
}

private final class UniversalUpscalerCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

/// 通用旗舰 CoreML 神经网络超分服务（统一驱动 SPAN / MangaJaNai / Real-CUGAN / RealPLKSR / Real-ESRGAN 及本地导入模型）
/// - 统一张量协议：输入 `[1, 3, T, T]` Float32 RGB [0, 1]，输出 `[1, 3, T*S, T*S]`
/// - 元数据驱动分块与重叠裁边：按每个模型的 `tileSize` 与 `overlapMargin` 消除大核/U-Net 拼缝
/// - 完整接入全局互斥门闩、后台瞬停取消、实时 `os_proc_available_memory()` 内存守卫与滚动微节流
public final class UniversalCoreMLUpscalerService: @unchecked Sendable {
    public static let shared = UniversalCoreMLUpscalerService()

    public static let minDimension: Int = 16

    private let serialQueue = DispatchQueue(
        label: "com.selfsigned.kedaonlinereader.universalcoreml.serial",
        qos: .utility
    )

    private var mlModelCache: [String: MLModel] = [:]
    private let modelCacheLock = NSLock()

    private init() {}

    public func clearModelCache() {
        modelCacheLock.lock()
        mlModelCache.removeAll()
        modelCacheLock.unlock()
    }

    public func evictCachedModel(id: String) {
        modelCacheLock.lock()
        mlModelCache.removeValue(forKey: id)
        modelCacheLock.unlock()
    }

    /// 执行已安装旗舰 CoreML 模型超分
    public func enhance(
        image: UIImage,
        modelID: String,
        bypassSizeLimit: Bool = false,
        progress: (@Sendable (String) -> Void)? = nil
    ) async throws -> UIImage {
        try Task.checkCancellation()
        guard UpscalerRuntimeGuard.shared.isGPUExecutionPermitted else {
            throw CancellationError()
        }

        guard let installed = FlagshipUpscalerModelRegistrySnapshot.installedRecord(for: modelID) else {
            let label = FlagshipUpscalerModelRegistrySnapshot.shortDisplayName(for: modelID)
            throw UniversalCoreMLUpscalerError.modelNotInstalled(label)
        }

        let descriptor = installed.record.descriptor
        let compiledURL = installed.compiledURL
        let scale = descriptor.scale

        let (width, height) = Self.pixelDimensions(of: image)
        guard width >= Self.minDimension && height >= Self.minDimension else {
            throw UniversalCoreMLUpscalerError.imageTooSmall(width: width, height: height)
        }

        let workingOverhead = Self.estimatedWorkingOverheadBytes(for: descriptor)
        _ = try UpscalerRuntimeGuard.shared.validateMemoryAndDimensions(
            width: width,
            height: height,
            scale: scale,
            bypassSizeLimit: bypassSizeLimit,
            workingOverheadBytes: workingOverhead
        )

        let preparedImage: UIImage
        if image.cgImage != nil && image.imageOrientation == .up {
            preparedImage = image
        } else {
            guard let decoded = Waifu2xService.forceDecodeToPixelImage(image) else {
                throw UniversalCoreMLUpscalerError.decodeFailed
            }
            preparedImage = decoded
        }

        try Task.checkCancellation()

        let acquiredGlobal = await UpscalerRuntimeGuard.shared.acquireExclusiveSlot()
        guard acquiredGlobal else {
            throw CancellationError()
        }
        defer { UpscalerRuntimeGuard.shared.releaseExclusiveSlot() }

        let cancelFlag = UniversalUpscalerCancellationFlag()
        let bgToken = UpscalerRuntimeGuard.shared.registerActiveCancellation {
            cancelFlag.cancel()
        }
        defer {
            UpscalerRuntimeGuard.shared.unregisterActiveCancellation(bgToken)
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.serialQueue.async {
                    if cancelFlag.isCancelled || !UpscalerRuntimeGuard.shared.isGPUExecutionPermitted {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    autoreleasepool {
                        do {
                            let result = try self.runTiledInference(
                                image: preparedImage,
                                descriptor: descriptor,
                                compiledURL: compiledURL,
                                bypassSizeLimit: bypassSizeLimit,
                                cancelFlag: cancelFlag,
                                progress: progress
                            )
                            continuation.resume(returning: result)
                        } catch {
                            continuation.resume(throwing: error)
                        }
                    }
                }
            }
        } onCancel: {
            cancelFlag.cancel()
        }
    }

    // MARK: - 元数据驱动无缝分块推理

    private func runTiledInference(
        image: UIImage,
        descriptor: FlagshipUpscalerModelDescriptor,
        compiledURL: URL,
        bypassSizeLimit: Bool,
        cancelFlag: UniversalUpscalerCancellationFlag,
        progress: (@Sendable (String) -> Void)?
    ) throws -> UIImage {
        if cancelFlag.isCancelled || !UpscalerRuntimeGuard.shared.isGPUExecutionPermitted {
            throw CancellationError()
        }

        guard let cgImage = image.cgImage else {
            throw UniversalCoreMLUpscalerError.decodeFailed
        }

        let width = cgImage.width
        let height = cgImage.height
        let scale = descriptor.scale
        let workingOverhead = Self.estimatedWorkingOverheadBytes(for: descriptor)
        let validated = try UpscalerRuntimeGuard.shared.validateMemoryAndDimensions(
            width: width,
            height: height,
            scale: scale,
            bypassSizeLimit: bypassSizeLimit,
            workingOverheadBytes: workingOverhead
        )
        let targetWidth = validated.targetWidth
        let targetHeight = validated.targetHeight
        let targetBytes = validated.targetBytes

        // 1. 提取原图 8-bit sRGB RGBA 像素缓冲
        let srcBytes = width * height * 4
        guard srcBytes > 0, let srcRawPtr = calloc(srcBytes, 1) else {
            throw UniversalCoreMLUpscalerError.memoryAllocationFailed
        }
        var srcFreed = false
        defer {
            if !srcFreed {
                free(srcRawPtr)
            }
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let srcBitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: srcRawPtr,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: srcBitmapInfo
        ) else {
            throw UniversalCoreMLUpscalerError.decodeFailed
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let srcPtr = srcRawPtr.bindMemory(to: UInt8.self, capacity: srcBytes)

        // 2. 分配目标大图 RGBA8 缓冲（零拷贝移交 CGDataProvider）
        guard targetBytes > 0, let dstRawPtr = malloc(targetBytes) else {
            throw UniversalCoreMLUpscalerError.memoryAllocationFailed
        }
        memset(dstRawPtr, 255, targetBytes)
        var dstOwnershipTransferred = false
        defer {
            if !dstOwnershipTransferred {
                free(dstRawPtr)
            }
        }
        let dstPtr = dstRawPtr.bindMemory(to: UInt8.self, capacity: targetBytes)

        // 3. 按模型元数据切分重叠分块网格
        let inputSize = descriptor.tileSize
        let margin = min(descriptor.overlapMargin, max(0, (inputSize - 16) / 2))
        let blockSize = max(16, inputSize - margin * 2)
        let fullOutTileSize = inputSize * scale
        let outMargin = margin * scale
        let validOutBlockSize = blockSize * scale

        let rects = Self.computeTileRects(width: width, height: height, step: blockSize)
        let totalTiles = rects.count
        guard totalTiles > 0 else {
            throw UniversalCoreMLUpscalerError.inferenceFailed("分块切片失败")
        }

        if cancelFlag.isCancelled || !UpscalerRuntimeGuard.shared.isGPUExecutionPermitted {
            throw CancellationError()
        }

        // 4. 加载已编译 CoreML MLProgram（每次常驻最多 1 个旗舰模型控制内存占用）
        let mlModel = try getOrLoadMLModel(id: descriptor.id, at: compiledURL)

        let resolvedInputName: String = {
            if mlModel.modelDescription.inputDescriptionsByName[descriptor.inputName] != nil {
                return descriptor.inputName
            }
            return mlModel.modelDescription.inputDescriptionsByName.keys.first ?? descriptor.inputName
        }()

        // 5. 准备固定 [1, 3, T, T] 输入张量（兼容全部静态单 Batch 旗舰模型并保持 ANE 零重编译）
        let inputArray = try MLMultiArray(
            shape: [1, 3, NSNumber(value: inputSize), NSNumber(value: inputSize)],
            dataType: .float32
        )
        let inStrides = Self.extract4DStrides(from: inputArray, tileSize: inputSize)
        let inputProvider = UniversalCoreMLFeatureProvider(inputName: resolvedInputName, input: inputArray)
        let inputCapacity = max(inputArray.count, inStrides.minRequiredCount)
        let inputPtr = inputArray.dataPointer.bindMemory(to: Float.self, capacity: inputCapacity)

        var rowR = [Float](repeating: 0, count: validOutBlockSize)
        var rowG = [Float](repeating: 0, count: validOutBlockSize)
        var rowB = [Float](repeating: 0, count: validOutBlockSize)
        var byteR = [UInt8](repeating: 0, count: validOutBlockSize)
        var byteG = [UInt8](repeating: 0, count: validOutBlockSize)
        var byteB = [UInt8](repeating: 0, count: validOutBlockSize)

        let inv255: Float = 1.0 / 255.0
        let progressThrottler = UpscaleProgressThrottler()

        // 6. 逐块执行 CoreML 推理并裁去重叠边距写回目标图
        for (tileIndex, rect) in rects.enumerated() {
            if cancelFlag.isCancelled || !UpscalerRuntimeGuard.shared.isGPUExecutionPermitted {
                throw CancellationError()
            }

            try autoreleasepool {
                let originX = Int(rect.origin.x)
                let originY = Int(rect.origin.y)
                let rBase = 0
                let gBase = inStrides.cStride
                let bBase = inStrides.cStride * 2

                for py in 0..<inputSize {
                    let sampleY = min(max(originY - margin + py, 0), height - 1)
                    let rowOffset = sampleY * width
                    let planeRow = py * inStrides.yStride

                    for px in 0..<inputSize {
                        let sampleX = min(max(originX - margin + px, 0), width - 1)
                        let pixelIdx = (rowOffset + sampleX) * 4
                        let offset = planeRow + px * inStrides.xStride

                        inputPtr[rBase + offset] = Float(srcPtr[pixelIdx]) * inv255
                        inputPtr[gBase + offset] = Float(srcPtr[pixelIdx + 1]) * inv255
                        inputPtr[bBase + offset] = Float(srcPtr[pixelIdx + 2]) * inv255
                    }
                }

                if cancelFlag.isCancelled || !UpscalerRuntimeGuard.shared.isGPUExecutionPermitted {
                    throw CancellationError()
                }

                let prediction = try mlModel.prediction(from: inputProvider)
                let outputArray: MLMultiArray
                if let direct = prediction.featureValue(for: descriptor.outputName)?.multiArrayValue {
                    outputArray = direct
                } else if let fallbackName = prediction.featureNames.first(where: { prediction.featureValue(for: $0)?.multiArrayValue != nil }),
                          let fallback = prediction.featureValue(for: fallbackName)?.multiArrayValue {
                    outputArray = fallback
                } else {
                    throw UniversalCoreMLUpscalerError.inferenceFailed("模型未返回有效图像张量（\(descriptor.outputName)）")
                }

                let outStrides = Self.extract4DStrides(from: outputArray, tileSize: fullOutTileSize)

                Self.writeCroppedOutputTile(
                    outputArray: outputArray,
                    strides: outStrides,
                    outMargin: outMargin,
                    validOutBlockSize: validOutBlockSize,
                    destOriginX: originX * scale,
                    destOriginY: originY * scale,
                    targetWidth: targetWidth,
                    targetHeight: targetHeight,
                    dstPixels: dstPtr,
                    rowR: &rowR,
                    rowG: &rowG,
                    rowB: &rowB,
                    byteR: &byteR,
                    byteG: &byteG,
                    byteB: &byteB
                )
            }

            let doneCount = tileIndex + 1
            let percent = Int(Double(doneCount) / Double(totalTiles) * 100)
            if progressThrottler.shouldEmit(percent: percent) {
                progress?("\(percent)%")
            }
            if doneCount < totalTiles {
                ReaderScrollActivityGate.shared.paceBlockingIfScrolling(milliseconds: 6)
            }
        }

        free(srcRawPtr)
        srcFreed = true

        // 7. 零拷贝封装最终超清 CGImage
        guard let provider = CGDataProvider(
            dataInfo: nil,
            data: dstRawPtr,
            size: targetBytes,
            releaseData: { _, data, _ in
                free(UnsafeMutableRawPointer(mutating: data))
            }
        ) else {
            throw UniversalCoreMLUpscalerError.inferenceFailed("无法创建位图数据提供者")
        }
        dstOwnershipTransferred = true

        let outBitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        guard let finalCG = CGImage(
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: targetWidth * 4,
            space: colorSpace,
            bitmapInfo: outBitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            throw UniversalCoreMLUpscalerError.inferenceFailed("拼接超分大图失败")
        }

        return UIImage(cgImage: finalCG, scale: 1.0, orientation: .up)
    }

    // MARK: - 切片网格与 vDSP 张量写出

    private static func estimatedWorkingOverheadBytes(for descriptor: FlagshipUpscalerModelDescriptor) -> Int {
        let weightBoost = Int(min(descriptor.sizeBytes * 2, 120 * 1024 * 1024))
        let base = descriptor.scale >= 4 ? 150 * 1024 * 1024 : 110 * 1024 * 1024
        return base + weightBoost
    }

    private static func computeTileRects(width: Int, height: Int, step: Int) -> [CGRect] {
        var xStarts: [Int] = []
        if width <= step {
            xStarts = [0]
        } else {
            var x = 0
            while x + step < width {
                xStarts.append(x)
                x += step
            }
            xStarts.append(width - step)
        }

        var yStarts: [Int] = []
        if height <= step {
            yStarts = [0]
        } else {
            var y = 0
            while y + step < height {
                yStarts.append(y)
                y += step
            }
            yStarts.append(height - step)
        }

        var rects: [CGRect] = []
        rects.reserveCapacity(xStarts.count * yStarts.count)
        for y in yStarts {
            for x in xStarts {
                rects.append(CGRect(x: x, y: y, width: step, height: step))
            }
        }
        return rects
    }

    private struct Tensor4DStrides {
        let cStride: Int
        let yStride: Int
        let xStride: Int
        let minRequiredCount: Int
    }

    private static func extract4DStrides(from array: MLMultiArray, tileSize: Int) -> Tensor4DStrides {
        let raw = array.strides.map { $0.intValue }
        let cStride: Int
        let yStride: Int
        let xStride: Int
        if raw.count >= 4 {
            let n = raw.count
            cStride = max(1, raw[n - 3])
            yStride = max(1, raw[n - 2])
            xStride = max(1, raw[n - 1])
        } else if raw.count == 3 {
            cStride = max(1, raw[0])
            yStride = max(1, raw[1])
            xStride = max(1, raw[2])
        } else {
            xStride = 1
            yStride = tileSize
            cStride = tileSize * tileSize
        }
        let maxIdx = 2 * cStride + (tileSize - 1) * yStride + (tileSize - 1) * xStride
        return Tensor4DStrides(
            cStride: cStride,
            yStride: yStride,
            xStride: xStride,
            minRequiredCount: maxIdx + 1
        )
    }

    @inline(__always)
    private static func clampToByte(_ value: Double) -> UInt8 {
        guard value.isFinite else { return 0 }
        let scaled = value * 255.0
        if scaled <= 0.0 { return 0 }
        if scaled >= 255.0 { return 255 }
        return UInt8(scaled)
    }

    private static func writeCroppedOutputTile(
        outputArray: MLMultiArray,
        strides: Tensor4DStrides,
        outMargin: Int,
        validOutBlockSize: Int,
        destOriginX: Int,
        destOriginY: Int,
        targetWidth: Int,
        targetHeight: Int,
        dstPixels: UnsafeMutablePointer<UInt8>,
        rowR: inout [Float],
        rowG: inout [Float],
        rowB: inout [Float],
        byteR: inout [UInt8],
        byteG: inout [UInt8],
        byteB: inout [UInt8]
    ) {
        let validXStart = max(0, -destOriginX)
        let validXEnd = min(validOutBlockSize, targetWidth - destOriginX)
        let validWidth = validXEnd - validXStart
        guard validWidth > 0 else { return }

        let validYStart = max(0, -destOriginY)
        let validYEnd = min(validOutBlockSize, targetHeight - destOriginY)
        guard validYStart < validYEnd else { return }

        let capacity = max(outputArray.count, strides.minRequiredCount)
        let dataType = outputArray.dataType

        if dataType == .float32 {
            let basePtr = outputArray.dataPointer.bindMemory(to: Float.self, capacity: capacity)
            let rPtr = basePtr
            let gPtr = basePtr.advanced(by: strides.cStride)
            let bPtr = basePtr.advanced(by: strides.cStride * 2)

            if strides.xStride == 1 {
                var scale255: Float = 255.0
                var low: Float = 0.0
                var high: Float = 255.0
                let count = vDSP_Length(validWidth)

                for sy in validYStart..<validYEnd {
                    let srcRowOffset = (outMargin + sy) * strides.yStride + (outMargin + validXStart)
                    let rSrc = rPtr.advanced(by: srcRowOffset)
                    let gSrc = gPtr.advanced(by: srcRowOffset)
                    let bSrc = bPtr.advanced(by: srcRowOffset)

                    rowR.withUnsafeMutableBufferPointer { buf in
                        guard let base = buf.baseAddress else { return }
                        vDSP_vsmul(rSrc, 1, &scale255, base, 1, count)
                        vDSP_vclip(base, 1, &low, &high, base, 1, count)
                        vDSP_vfixu8(base, 1, &byteR, 1, count)
                    }
                    rowG.withUnsafeMutableBufferPointer { buf in
                        guard let base = buf.baseAddress else { return }
                        vDSP_vsmul(gSrc, 1, &scale255, base, 1, count)
                        vDSP_vclip(base, 1, &low, &high, base, 1, count)
                        vDSP_vfixu8(base, 1, &byteG, 1, count)
                    }
                    rowB.withUnsafeMutableBufferPointer { buf in
                        guard let base = buf.baseAddress else { return }
                        vDSP_vsmul(bSrc, 1, &scale255, base, 1, count)
                        vDSP_vclip(base, 1, &low, &high, base, 1, count)
                        vDSP_vfixu8(base, 1, &byteB, 1, count)
                    }

                    let dy = destOriginY + sy
                    var dstIdx = (dy * targetWidth + destOriginX + validXStart) * 4
                    for x in 0..<validWidth {
                        dstPixels[dstIdx]     = byteR[x]
                        dstPixels[dstIdx + 1] = byteG[x]
                        dstPixels[dstIdx + 2] = byteB[x]
                        dstPixels[dstIdx + 3] = 255
                        dstIdx += 4
                    }
                }
                return
            }

            for sy in validYStart..<validYEnd {
                let dy = destOriginY + sy
                let srcRow = (outMargin + sy) * strides.yStride
                let dstRow = dy * targetWidth
                for sx in validXStart..<validXEnd {
                    let srcIdx = srcRow + (outMargin + sx) * strides.xStride
                    let dstIdx = (dstRow + destOriginX + sx) * 4
                    dstPixels[dstIdx]     = clampToByte(Double(rPtr[srcIdx]))
                    dstPixels[dstIdx + 1] = clampToByte(Double(gPtr[srcIdx]))
                    dstPixels[dstIdx + 2] = clampToByte(Double(bPtr[srcIdx]))
                    dstPixels[dstIdx + 3] = 255
                }
            }
            return
        }

        #if arch(arm64)
        if #available(iOS 14.0, *), dataType.rawValue == 0x10010 {
            let basePtr = outputArray.dataPointer.bindMemory(to: Float16.self, capacity: capacity)
            let rPtr = basePtr
            let gPtr = basePtr.advanced(by: strides.cStride)
            let bPtr = basePtr.advanced(by: strides.cStride * 2)
            for sy in validYStart..<validYEnd {
                let dy = destOriginY + sy
                let srcRow = (outMargin + sy) * strides.yStride
                let dstRow = dy * targetWidth
                for sx in validXStart..<validXEnd {
                    let srcIdx = srcRow + (outMargin + sx) * strides.xStride
                    let dstIdx = (dstRow + destOriginX + sx) * 4
                    dstPixels[dstIdx]     = clampToByte(Double(rPtr[srcIdx]))
                    dstPixels[dstIdx + 1] = clampToByte(Double(gPtr[srcIdx]))
                    dstPixels[dstIdx + 2] = clampToByte(Double(bPtr[srcIdx]))
                    dstPixels[dstIdx + 3] = 255
                }
            }
            return
        }
        #endif

        for sy in validYStart..<validYEnd {
            let dy = destOriginY + sy
            let srcRow = (outMargin + sy) * strides.yStride
            let dstRow = dy * targetWidth
            for sx in validXStart..<validXEnd {
                let srcIdx = srcRow + (outMargin + sx) * strides.xStride
                let dstIdx = (dstRow + destOriginX + sx) * 4
                dstPixels[dstIdx]     = clampToByte(outputArray[srcIdx].doubleValue)
                dstPixels[dstIdx + 1] = clampToByte(outputArray[srcIdx + strides.cStride].doubleValue)
                dstPixels[dstIdx + 2] = clampToByte(outputArray[srcIdx + strides.cStride * 2].doubleValue)
                dstPixels[dstIdx + 3] = 255
            }
        }
    }

    // MARK: - 模型缓存加载

    private func getOrLoadMLModel(id: String, at url: URL) throws -> MLModel {
        modelCacheLock.lock()
        defer { modelCacheLock.unlock() }

        if let cached = mlModelCache[id] {
            return cached
        }

        if mlModelCache.count >= 1 {
            mlModelCache.removeAll()
        }

        let primaryUnits: MLComputeUnits
        if #available(iOS 16.0, *) {
            primaryUnits = .all
        } else {
            primaryUnits = .cpuAndGPU
        }

        let config = MLModelConfiguration()
        config.computeUnits = primaryUnits

        let model: MLModel
        do {
            model = try MLModel(contentsOf: url, configuration: config)
        } catch {
            let fallbackConfig = MLModelConfiguration()
            fallbackConfig.computeUnits = .cpuOnly
            model = try MLModel(contentsOf: url, configuration: fallbackConfig)
        }

        mlModelCache[id] = model
        return model
    }

    private static func pixelDimensions(of image: UIImage) -> (width: Int, height: Int) {
        if let cg = image.cgImage {
            switch image.imageOrientation {
            case .left, .leftMirrored, .right, .rightMirrored:
                return (cg.height, cg.width)
            default:
                return (cg.width, cg.height)
            }
        }
        return (Int(image.size.width * image.scale), Int(image.size.height * image.scale))
    }
}

private final class UniversalCoreMLFeatureProvider: MLFeatureProvider {
    let inputName: String
    let input: MLMultiArray

    init(inputName: String, input: MLMultiArray) {
        self.inputName = inputName
        self.input = input
    }

    var featureNames: Set<String> {
        [inputName]
    }

    func featureValue(for featureName: String) -> MLFeatureValue? {
        if featureName == inputName {
            return MLFeatureValue(multiArray: input)
        }
        return nil
    }
}
