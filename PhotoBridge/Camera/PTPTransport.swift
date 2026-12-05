import Foundation
@preconcurrency import ImageCaptureCore

@MainActor
final class PTPTransport {
    private struct Request {
        let token: UUID
        var continuation: CheckedContinuation<Data, any Error>?
        let timeout: Task<Void, Never>
    }

    private var request: Request?
    private var transactionID: UInt32 = 0

    var isBusy: Bool { request != nil }

    func send(
        _ operation: UInt16,
        parameters: [UInt32] = [],
        data: Data? = nil,
        to device: ICCameraDevice
    ) async throws -> Data {
        try Task.checkCancellation()
        guard request == nil else { throw PTPError.busy }
        guard parameters.count <= 5 else { throw PTPError.invalidCommand }

        transactionID = transactionID == .max ? 1 : transactionID + 1
        var command = Data()
        command.appendPTP(UInt32(12 + 4 * parameters.count))
        command.appendPTP(UInt16(1))
        command.appendPTP(operation)
        command.appendPTP(transactionID)
        for parameter in parameters { command.appendPTP(parameter) }

        let token = UUID()
        let deadline: Duration = operation == 0x1001 ? .seconds(35) : .seconds(12)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let timeout = Task { [weak self] in
                    do {
                        try await Task.sleep(for: deadline)
                        self?.finishWaiting(for: token, throwing: PTPError.timedOut)
                    } catch is CancellationError {
                        return
                    } catch {}
                }
                request = Request(token: token, continuation: continuation, timeout: timeout)
                device.requestSendPTPCommand(command, outData: data) { [weak self] first, second, error in
                    Task { @MainActor in
                        self?.receive(token: token, operation: operation, first: first, second: second, error: error)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finishWaiting(for: token, throwing: CancellationError())
            }
        }
    }

    func reset() {
        let pending = request
        request = nil
        transactionID = 0
        pending?.timeout.cancel()
        pending?.continuation?.resume(throwing: PTPError.disconnected)
    }

    private func finishWaiting(for token: UUID, throwing error: any Error) {
        guard request?.token == token, let continuation = request?.continuation else { return }
        request?.timeout.cancel()
        request?.continuation = nil
        // ImageCaptureCore cannot cancel a PTP request already on the wire.
        // Keep the slot occupied until its callback arrives or the session closes.
        continuation.resume(throwing: error)
    }

    private func receive(token: UUID, operation: UInt16, first: Data, second: Data, error: (any Error)?) {
        guard let pending = request, pending.token == token else { return }
        request = nil
        pending.timeout.cancel()
        guard let continuation = pending.continuation else { return }
        if let error {
            continuation.resume(throwing: error)
        } else {
            continuation.resume(with: Result { try Self.payload(operation: operation, first: first, second: second) })
        }
    }

    private struct ContainerHeader {
        let type: UInt16
        let code: UInt16

        init?(_ data: Data) {
            var reader = PTPDataReader(data)
            guard let length = try? reader.read(UInt32.self), length >= 12, length == data.count,
                  let type = try? reader.read(UInt16.self),
                  let code = try? reader.read(UInt16.self) else { return nil }
            self.type = type
            self.code = code
        }

        var responseCode: UInt16? {
            let category = code & 0xF000
            guard type == 3, category == 0x2000 || category == 0xA000 else { return nil }
            return code
        }
    }

    private static func payload(operation: UInt16, first: Data, second: Data) throws -> Data {
        let code: UInt16
        let data: Data
        // Identify the response container by type. Return the other buffer as its data phase.
        if let response = ContainerHeader(second)?.responseCode {
            code = response
            data = first
        } else if let response = ContainerHeader(first)?.responseCode {
            code = response
            data = second
        } else {
            throw PTPError.malformedData
        }
        guard code == 0x2001 else { throw PTPError.response(code) }
        if let header = ContainerHeader(data), header.type == 2, header.code == operation {
            return Data(data.dropFirst(12))
        }
        return data
    }
}
