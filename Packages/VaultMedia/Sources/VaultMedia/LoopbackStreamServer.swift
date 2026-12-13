// swiftlint:disable cyclomatic_complexity function_body_length
import Foundation

/// 루프백 프록시 서버 오류입니다.
public enum LoopbackStreamServerError: Error, Equatable, Sendable {
    /// 127.0.0.1 임의 포트 바인딩에 실패했습니다.
    case bindFailed
}

extension LoopbackStreamServerError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .bindFailed:
            "재생 서버를 시작하지 못했어요."
        }
    }
}

#if canImport(Network)
    import Network

    /// 256비트 토큰으로 보호되는 127.0.0.1 루프백 HTTP 프록시입니다.
    ///
    /// AVFoundation이 열지 못하는 형식을 VLCKit으로 재생할 때 쓰는 2차
    /// 경로입니다. VLCKit에는 이 서버가 발급한 URL만 넘기고, 평문 바이트는
    /// `MediaDataProvider`가 구간 단위로 공급합니다. 토큰이 맞지 않으면
    /// 401, 없는 항목은 404로 답하며 경로·토큰을 응답에 노출하지 않습니다.
    ///
    /// 백그라운드 복귀 시 소켓이 죽어 있을 수 있으므로, 앱은 포그라운드
    /// 복귀 시점에 `rebind()`를 호출해야 합니다. 재바인딩하면 포트가
    /// 바뀌므로(토큰은 유지) 재생 URL은 다시 발급받아야 합니다.
    public final class LoopbackStreamServer: @unchecked Sendable {
        private let provider: any MediaDataProvider
        private let queue = DispatchQueue(label: "local.cloudvault.loopback-proxy")
        private let lock = NSLock()
        private var listener: NWListener?
        private var boundPort: UInt16?
        private var registry = LoopbackStreamRegistry()

        /// 이 서버 인스턴스의 세션 토큰입니다. 인스턴스를 새로 만들면 바뀝니다.
        public let token: LoopbackStreamTokenValue

        public init(provider: any MediaDataProvider) {
            self.provider = provider
            token = LoopbackStreamTokenValue.make()
        }

        /// 현재 바인딩된 포트입니다. 시작 전이거나 준비 중이면 `nil`입니다.
        public var port: UInt16? {
            lock.lock()
            defer { lock.unlock() }
            return boundPort
        }

        public var isRunning: Bool {
            lock.lock()
            defer { lock.unlock() }
            return listener != nil
        }

        /// 127.0.0.1 임의 포트에 바인딩해 수신을 시작합니다.
        /// 실제 포트는 리스너가 준비된 뒤 `port`로 확인할 수 있습니다.
        public func start() throws {
            try bind()
        }

        /// 수신을 멈추고 리스너를 닫습니다. 등록된 스트림 매핑도 지웁니다.
        public func stop() {
            lock.lock()
            let current = listener
            listener = nil
            boundPort = nil
            registry.removeAll()
            lock.unlock()
            current?.cancel()
        }

        /// 리스너를 닫고 다시 바인딩합니다. 백그라운드 복귀 시 앱이 호출합니다.
        public func rebind() throws {
            stop()
            try bind()
        }

        /// 항목 재생 URL을 발급합니다. 서버가 아직 준비되지 않았으면 `nil`입니다.
        ///
        /// URL에는 항목 ID가 들어가지 않으므로, 발급 시점에 파일명→항목
        /// 매핑을 레지스트리에 등록합니다. 같은 파일명을 다시 발급하면
        /// 최신 항목으로 교체됩니다.
        public func url(itemID: String, fileName: String) -> URL? {
            guard let port else { return nil }
            lock.lock()
            registry.register(itemID: itemID, fileName: fileName)
            lock.unlock()
            return URL(string: "http://127.0.0.1:\(port)\(token.path(fileName: fileName))")
        }

        private func registeredItemID(forFileName fileName: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return registry.itemID(forFileName: fileName)
        }

        private func bind() throws {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
                host: NWEndpoint.Host("127.0.0.1"),
                port: .any
            )
            let newListener: NWListener
            do {
                newListener = try NWListener(using: parameters)
            } catch {
                throw LoopbackStreamServerError.bindFailed
            }
            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            newListener.stateUpdateHandler = { [weak self, weak newListener] state in
                guard let self else { return }
                switch state {
                case .ready:
                    setBoundPort(newListener?.port?.rawValue)
                case .failed, .cancelled:
                    setBoundPort(nil)
                default:
                    break
                }
            }
            lock.lock()
            let previous = listener
            listener = newListener
            boundPort = nil
            lock.unlock()
            previous?.cancel()
            newListener.start(queue: queue)
        }

        private func setBoundPort(_ port: UInt16?) {
            lock.lock()
            boundPort = port
            lock.unlock()
        }

        private func accept(_ connection: NWConnection) {
            connection.start(queue: queue)
            receiveHead(connection: connection, buffer: Data())
        }

        /// 요청 머리(`\r\n\r\n`까지)를 최대 16KB까지 읽습니다.
        private func receiveHead(connection: NWConnection, buffer: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
                guard let self else {
                    connection.cancel()
                    return
                }
                var buffer = buffer
                if let data { buffer.append(data) }
                if let headEnd = buffer.range(of: Data("\r\n\r\n".utf8)) {
                    let headData = Data(buffer[..<headEnd.upperBound])
                    let box = ConnectionBox(connection: connection)
                    Task { await self.respond(box: box, headData: headData) }
                    return
                }
                if isComplete || error != nil || buffer.count > 16_384 {
                    connection.cancel()
                    return
                }
                receiveHead(connection: connection, buffer: buffer)
            }
        }

        private func respond(box: ConnectionBox, headData: Data) async {
            guard let request = LoopbackProxyRequest.parse(data: headData) else {
                await sendAndClose(LoopbackProxyResponse.notFound(), box: box)
                return
            }
            guard request.method == "GET" || request.isHead else {
                await sendAndClose(LoopbackProxyResponse.methodNotAllowed(), box: box)
                return
            }
            guard let parsed = LoopbackStreamTokenValue.parse(path: request.path) else {
                await sendAndClose(LoopbackProxyResponse.notFound(), box: box)
                return
            }
            guard token.matches(candidate: parsed.token) else {
                await sendAndClose(LoopbackProxyResponse.unauthorized(), box: box)
                return
            }
            guard let itemID = registeredItemID(forFileName: parsed.fileName) else {
                await sendAndClose(LoopbackProxyResponse.notFound(), box: box)
                return
            }

            let totalSize: Int64
            do {
                totalSize = try await provider.plainSize(itemID: itemID)
            } catch {
                await sendAndClose(LoopbackProxyResponse.notFound(), box: box)
                return
            }

            let contentType = MediaContentTypes.mimeType(
                forExtension: MediaContentTypes.fileExtension(ofFileName: parsed.fileName)
            )
            let range: Range<Int64>
            let head: LoopbackProxyResponse
            switch ByteRangeParser.parse(header: request.rangeHeader, totalSize: totalSize) {
            case .unsatisfiable:
                await sendAndClose(
                    LoopbackProxyResponse.rangeNotSatisfiable(totalSize: totalSize),
                    box: box
                )
                return
            case let .range(parsedRange):
                range = parsedRange
                head = .partialContent(
                    contentType: contentType, range: parsedRange, totalSize: totalSize
                )
            case .full, .invalid:
                range = 0 ..< totalSize
                head = .ok(contentType: contentType, contentLength: totalSize)
            }

            guard await send(head.serializedHead(), box: box) else {
                box.connection.cancel()
                return
            }
            if !request.isHead {
                await streamBody(itemID: itemID, range: range, box: box)
            }
            finish(box: box)
        }

        /// 본문을 1MB 블록 단위로 읽어 흘려보냅니다. 중간 실패 시 연결을 끊습니다.
        private func streamBody(itemID: String, range: Range<Int64>, box: ConnectionBox) async {
            var offset = range.lowerBound
            let blockSize = Int64(VaultMediaModule.streamBlockByteCount)
            while offset < range.upperBound {
                let chunkEnd = min(range.upperBound, offset + blockSize)
                let data: Data
                do {
                    data = try await provider.readPlainRange(
                        itemID: itemID,
                        range: offset ..< chunkEnd
                    )
                } catch {
                    box.connection.cancel()
                    return
                }
                if data.isEmpty { break }
                guard await send(data, box: box) else {
                    box.connection.cancel()
                    return
                }
                offset += Int64(data.count)
            }
        }

        private func sendAndClose(_ response: LoopbackProxyResponse, box: ConnectionBox) async {
            _ = await send(response.serialized(), box: box)
            finish(box: box)
        }

        private func send(_ data: Data, box: ConnectionBox) async -> Bool {
            await withCheckedContinuation { continuation in
                box.connection.send(content: data, completion: .contentProcessed { error in
                    continuation.resume(returning: error == nil)
                })
            }
        }

        private func finish(box: ConnectionBox) {
            box.connection.send(
                content: nil,
                contentContext: .finalMessage,
                isComplete: true,
                completion: .contentProcessed { _ in
                    box.connection.cancel()
                }
            )
        }
    }

    /// Sendable이 아닌 NWConnection을 Task로 넘기기 위한 박스입니다.
    /// 연결 하나는 응답 Task 하나만 다룹니다.
    private final class ConnectionBox: @unchecked Sendable {
        let connection: NWConnection
        init(connection: NWConnection) {
            self.connection = connection
        }
    }
#endif
// swiftlint:enable cyclomatic_complexity function_body_length
