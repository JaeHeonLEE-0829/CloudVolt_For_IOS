import Foundation

/// 스트리밍 URL(`cloudvault-stream://stream/<항목ID>/<파일명>`)을 만들고
/// 해석하는 순수 도우미입니다.
public enum VaultStreamURL {
    public static func make(itemID: String, fileName: String) -> URL? {
        let encodedID = LoopbackPathCodec.encodeSegment(itemID)
        let encodedName = LoopbackPathCodec.encodeSegment(fileName)
        return URL(
            string: "\(VaultMediaModule.streamURLScheme)://stream/\(encodedID)/\(encodedName)"
        )
    }

    /// 스트리밍 URL에서 항목 ID와 파일명을 뽑습니다. 형식이 다르면 `nil`입니다.
    public static func parse(_ url: URL) -> (itemID: String, fileName: String)? {
        guard url.scheme == VaultMediaModule.streamURLScheme,
              url.host == "stream"
        else { return nil }
        let segments = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard segments.count == 2,
              let itemID = LoopbackPathCodec.decodeSegment(String(segments[0])),
              let fileName = LoopbackPathCodec.decodeSegment(String(segments[1])),
              !itemID.isEmpty
        else { return nil }
        return (itemID: itemID, fileName: fileName)
    }
}

#if canImport(AVFoundation)
    import AVFoundation

    /// AVFoundation이 요청하는 바이트 구간을 `MediaDataProvider`로 채우는
    /// 리소스 로더 델리게이트입니다. 소켓을 열지 않는 1차 스트리밍 경로입니다.
    ///
    /// 수명 주의: `AVAssetResourceLoader`는 델리게이트를 약하게 참조합니다.
    /// 재생이 끝날 때까지 이 객체를 강하게 붙잡아야 하며,
    /// `VaultStreamingAssetFactory.makeAsset`이 자산과 함께 반환하는 이유입니다.
    public final class VaultResourceLoaderDelegate: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
        private let itemID: String
        private let fileExtension: String
        private let provider: any MediaDataProvider

        private let lock = NSLock()
        private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

        public init(
            itemID: String,
            fileExtension: String,
            provider: any MediaDataProvider
        ) {
            self.itemID = itemID
            self.fileExtension = MediaContentTypes.normalizedExtension(fileExtension)
            self.provider = provider
            super.init()
        }

        public func resourceLoader(
            _: AVAssetResourceLoader,
            shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
        ) -> Bool {
            // AVAssetResourceLoadingRequest는 Sendable이 아니지만, 이 요청에 대한
            // 응답은 아래 Task 하나만 수행하므로 박스로 감싸 전달합니다.
            let box = LoadingRequestBox(request: loadingRequest)
            let key = ObjectIdentifier(loadingRequest)
            let task = Task { [weak self] in
                await self?.fulfill(box)
                self?.removeTask(for: key)
            }
            lock.lock()
            tasks[key] = task
            lock.unlock()
            return true
        }

        public func resourceLoader(
            _: AVAssetResourceLoader,
            didCancel loadingRequest: AVAssetResourceLoadingRequest
        ) {
            let key = ObjectIdentifier(loadingRequest)
            lock.lock()
            let task = tasks.removeValue(forKey: key)
            lock.unlock()
            task?.cancel()
        }

        private func removeTask(for key: ObjectIdentifier) {
            lock.lock()
            tasks.removeValue(forKey: key)
            lock.unlock()
        }

        private func fulfill(_ box: LoadingRequestBox) async {
            let loadingRequest = box.request
            do {
                let totalSize = try await provider.plainSize(itemID: itemID)
                if let info = loadingRequest.contentInformationRequest {
                    info.contentType = MediaContentTypes.uti(forExtension: fileExtension)
                    info.contentLength = totalSize
                    info.isByteRangeAccessSupported = true
                }
                if let dataRequest = loadingRequest.dataRequest {
                    try await respond(to: dataRequest, totalSize: totalSize, box: box)
                }
                if !loadingRequest.isCancelled {
                    loadingRequest.finishLoading()
                }
            } catch {
                if !loadingRequest.isCancelled, !Task.isCancelled {
                    loadingRequest.finishLoading(with: error)
                }
            }
        }

        private func respond(
            to dataRequest: AVAssetResourceLoadingDataRequest,
            totalSize: Int64,
            box: LoadingRequestBox
        ) async throws {
            let start = dataRequest.requestedOffset
            let end: Int64 = if dataRequest.requestsAllDataToEndOfResource {
                totalSize
            } else {
                min(totalSize, start + Int64(dataRequest.requestedLength))
            }
            guard start >= 0, start < end else { return }

            var offset = start
            let blockSize = Int64(VaultMediaModule.streamBlockByteCount)
            while offset < end {
                try Task.checkCancellation()
                if box.request.isCancelled { return }
                let chunkEnd = min(end, offset + blockSize)
                let data = try await provider.readPlainRange(
                    itemID: itemID,
                    range: offset ..< chunkEnd
                )
                if data.isEmpty { break }
                dataRequest.respond(with: data)
                offset += Int64(data.count)
            }
        }
    }

    /// Sendable이 아닌 로딩 요청을 Task로 넘기기 위한 박스입니다.
    /// 응답 책임은 박스를 받은 Task 하나에만 있습니다.
    private final class LoadingRequestBox: @unchecked Sendable {
        let request: AVAssetResourceLoadingRequest
        init(request: AVAssetResourceLoadingRequest) {
            self.request = request
        }
    }

    /// 스트리밍용 `AVURLAsset`과 델리게이트를 함께 만드는 팩토리입니다.
    public enum VaultStreamingAssetFactory {
        /// 자산과 델리게이트를 반환합니다.
        ///
        /// 델리게이트는 자산이 약하게만 참조하므로, 호출 측은 재생이 끝날
        /// 때까지 반환된 델리게이트를 강하게 보관해야 합니다. 보관하지 않으면
        /// 로딩 요청에 아무도 응답하지 않아 재생이 멈춥니다.
        public static func makeAsset(
            itemID: String,
            fileExtension: String,
            provider: any MediaDataProvider
        ) -> (asset: AVURLAsset, delegate: VaultResourceLoaderDelegate)? {
            let ext = MediaContentTypes.normalizedExtension(fileExtension)
            let fileName = ext.isEmpty ? "stream" : "stream.\(ext)"
            guard let url = VaultStreamURL.make(itemID: itemID, fileName: fileName) else {
                return nil
            }
            let asset = AVURLAsset(url: url)
            let delegate = VaultResourceLoaderDelegate(
                itemID: itemID,
                fileExtension: ext,
                provider: provider
            )
            asset.resourceLoader.setDelegate(
                delegate,
                queue: DispatchQueue(label: "local.cloudvault.resource-loader")
            )
            return (asset: asset, delegate: delegate)
        }
    }
#endif
