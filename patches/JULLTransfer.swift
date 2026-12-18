//
//  JULLTransfer.swift
//  JULL
//
//  Phone -> Apple TV data transfer over the local network, with no server.
//  The TV shows a QR code holding only an ephemeral public key and its
//  Bonjour service name. The phone scans it, discovers that exact service,
//  and sends the payload sealed with ChaChaPoly under a Curve25519 shared
//  secret, so API keys and subscription credentials never travel in plain
//  text and never leave the home network. The TV shows a summary and only
//  applies anything after the viewer confirms with the remote.
//

import Combine
import CryptoKit
import Foundation
import Network
import SwiftData
import SwiftUI
#if os(iOS)
    import AVFoundation
    import UIKit
#endif
#if os(tvOS)
    import Darwin

    /// بعد استلام البيانات يطلب التطبيق إعادة فتحه لتظهر الاشتراكات؛
    /// هذا الزر يغلقه فعلياً بدل ترك المستخدم يبحث عن الإغلاق.
    enum JULLAppCloser {
        static func close() { exit(0) }
    }
#endif

// MARK: - Payload

struct JULLTransferPayload: Codable {
    struct PlaylistData: Codable {
        var name: String
        var serverURL: String
        var username: String
        var password: String
        var sourceTypeRaw: String
        var epgURL: String?
        var macAddress: String?
    }

    var version: Int = 1
    /// infoKey -> value, only non-empty keys.
    var apiKeys: [String: String]
    var playlists: [PlaylistData]
    /// External commentator audio sources from the phone (optional so
    /// payloads from older builds still decode).
    var externalSources: [ExternalAudioSource]?

    var summary: String {
        "مفاتيح API: \(apiKeys.count) · اشتراكات: \(playlists.count) · مصادر صوتية: \(externalSources?.count ?? 0)"
    }
}

private struct JULLTransferInvitation: Codable {
    var version: Int = 1
    var service: String
    var publicKey: String // base64 Curve25519 public key
}

private struct JULLTransferEnvelope: Codable {
    var senderPublicKey: String // base64
    var sealed: String // base64 ChaChaPoly combined box
}

private enum JULLTransferCrypto {
    static let serviceType = "_jull-transfer._tcp"
    static let maxPayloadBytes = 2 * 1024 * 1024

    static func symmetricKey(sharedSecret: SharedSecret) -> SymmetricKey {
        sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data("jull-transfer-v1".utf8),
            sharedInfo: Data(),
            outputByteCount: 32
        )
    }

    static func seal(_ payload: JULLTransferPayload, to recipient: Curve25519.KeyAgreement.PublicKey) throws -> Data {
        let sender = Curve25519.KeyAgreement.PrivateKey()
        let shared = try sender.sharedSecretFromKeyAgreement(with: recipient)
        let plain = try JSONEncoder().encode(payload)
        let box = try ChaChaPoly.seal(plain, using: symmetricKey(sharedSecret: shared))
        let envelope = JULLTransferEnvelope(
            senderPublicKey: sender.publicKey.rawRepresentation.base64EncodedString(),
            sealed: box.combined.base64EncodedString()
        )
        return try JSONEncoder().encode(envelope)
    }

    static func open(_ data: Data, with privateKey: Curve25519.KeyAgreement.PrivateKey) throws -> JULLTransferPayload {
        let envelope = try JSONDecoder().decode(JULLTransferEnvelope.self, from: data)
        guard let senderRaw = Data(base64Encoded: envelope.senderPublicKey),
              let sealed = Data(base64Encoded: envelope.sealed)
        else { throw JULLTransferError.badData }
        let sender = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: senderRaw)
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: sender)
        let box = try ChaChaPoly.SealedBox(combined: sealed)
        let plain = try ChaChaPoly.open(box, using: symmetricKey(sharedSecret: shared))
        return try JSONDecoder().decode(JULLTransferPayload.self, from: plain)
    }

    static func framed(_ data: Data) -> Data {
        var length = UInt32(data.count).bigEndian
        var out = Data(bytes: &length, count: 4)
        out.append(data)
        return out
    }
}

enum JULLTransferError: Error {
    case badData
    case notFound
    case failed(String)
}

// MARK: - Receiver (Apple TV)

#if os(tvOS)
    @MainActor
    final class JULLTransferReceiver: ObservableObject {
        enum State: Equatable {
            case idle
            case waiting
            case received(String) // summary, awaiting confirmation
            case done(String)
            case failed(String)
        }

        @Published private(set) var state: State = .idle
        @Published private(set) var invitationText: String?
        private(set) var pendingPayload: JULLTransferPayload?

        private var listener: NWListener?
        private var privateKey: Curve25519.KeyAgreement.PrivateKey?

        func start() {
            stop()
            let key = Curve25519.KeyAgreement.PrivateKey()
            privateKey = key
            let serviceName = "JULL-\(String(UUID().uuidString.prefix(8)))"
            do {
                let listener = try NWListener(using: .tcp)
                listener.service = NWListener.Service(name: serviceName, type: JULLTransferCrypto.serviceType)
                listener.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in self?.accept(connection) }
                }
                listener.stateUpdateHandler = { [weak self] listenerState in
                    if case .failed(let error) = listenerState {
                        Task { @MainActor in
                            self?.state = .failed("تعذّر بدء الاستقبال: \(error.localizedDescription)")
                        }
                    }
                }
                listener.start(queue: .main)
                self.listener = listener
                let invitation = JULLTransferInvitation(
                    service: serviceName,
                    publicKey: key.publicKey.rawRepresentation.base64EncodedString()
                )
                if let data = try? JSONEncoder().encode(invitation) {
                    invitationText = String(decoding: data, as: UTF8.self)
                }
                state = .waiting
            } catch {
                state = .failed("تعذّر بدء الاستقبال: \(error.localizedDescription)")
            }
        }

        func stop() {
            listener?.cancel()
            listener = nil
            privateKey = nil
            invitationText = nil
            pendingPayload = nil
            if state == .waiting { state = .idle }
        }

        private func accept(_ connection: NWConnection) {
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, _, error in
                guard let self else { return }
                Task { @MainActor in
                    guard error == nil, let data, data.count == 4 else {
                        connection.cancel()
                        return
                    }
                    let length = data.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                    guard length > 0, length <= JULLTransferCrypto.maxPayloadBytes else {
                        connection.cancel()
                        return
                    }
                    connection.receive(minimumIncompleteLength: Int(length), maximumLength: Int(length)) { body, _, _, bodyError in
                        Task { @MainActor in
                            defer { connection.cancel() }
                            guard bodyError == nil, let body, let key = self.privateKey,
                                  let payload = try? JULLTransferCrypto.open(body, with: key)
                            else {
                                self.state = .failed("وصلت بيانات غير صالحة، حاول مرة أخرى.")
                                return
                            }
                            self.pendingPayload = payload
                            self.state = .received(payload.summary)
                            self.listener?.cancel()
                            self.listener = nil
                        }
                    }
                }
            }
        }

        /// Applies the confirmed payload. Existing playlists with the same
        /// server + username are kept, never duplicated or overwritten.
        func apply(context: ModelContext) {
            guard let payload = pendingPayload else { return }
            for (infoKey, value) in payload.apiKeys {
                JULLAPIKeys.save(value, for: infoKey)
            }
            let existing = (try? context.fetch(FetchDescriptor<Playlist>())) ?? []
            var added = 0
            for item in payload.playlists {
                let duplicate = existing.contains {
                    $0.serverURL == item.serverURL && $0.username == item.username
                }
                guard !duplicate else { continue }
                let playlist = Playlist(
                    name: item.name,
                    serverURL: item.serverURL,
                    username: item.username,
                    password: item.password
                )
                playlist.sourceTypeRaw = item.sourceTypeRaw
                playlist.epgURL = item.epgURL
                playlist.macAddress = item.macAddress
                context.insert(playlist)
                added += 1
            }
            try? context.save()
            if let incoming = payload.externalSources, !incoming.isEmpty {
                var merged = ExternalAudioStore.sources
                for source in incoming where ExternalAudioStore.normalizedURL(source.urlString) != nil
                    && !merged.contains(where: { $0.urlString == source.urlString }) {
                    merged.append(source)
                }
                ExternalAudioStore.sources = merged
            }
            pendingPayload = nil
            invitationText = nil
            state = .done("تم الاستلام: \(payload.apiKeys.count) مفاتيح و\(added) اشتراكات جديدة. أعد فتح التطبيق لتظهر الاشتراكات وتُزامَن.")
        }

        func cancelPending() {
            pendingPayload = nil
            state = .idle
        }
    }

    struct JULLTransferReceiverView: View {
        /// يُستدعى بعد تطبيق البيانات، ليبدّل الغطاء زر «رجوع» بزر «إغلاق التطبيق».
        var onFinished: (() -> Void)? = nil
        @StateObject private var receiver = JULLTransferReceiver()
        @Environment(\.modelContext) private var modelContext

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                Text(verbatim: "استلام بياناتي من الآيفون")
                    .font(.title3.bold())
                Text(verbatim: "على الآيفون افتح JULL ثم الإعدادات ثم مفاتيح API ثم «إرسال بياناتي إلى Apple TV» وامسح الرمز. النقل مشفّر داخل شبكتك المحلية فقط، ولا يُطبَّق شيء إلا بعد تأكيدك هنا.")
                    .foregroundStyle(.secondary)

                switch receiver.state {
                case .idle:
                    Button {
                        receiver.start()
                    } label: {
                        Text(verbatim: "بدء الاستقبال وعرض الرمز")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.black)
                case .waiting:
                    if let invitation = receiver.invitationText {
                        QRCodeView(string: invitation)
                            .frame(width: 320, height: 320)
                            .padding(16)
                            .background(.white, in: RoundedRectangle(cornerRadius: 16))
                    }
                    Text(verbatim: "بانتظار الآيفون… تأكد أن الجهازين على نفس الشبكة.")
                        .foregroundStyle(.secondary)
                    Button {
                        receiver.stop()
                    } label: {
                        Text(verbatim: "إلغاء")
                    }
                    .buttonStyle(.bordered)
                case .received(let summary):
                    Label {
                        Text(verbatim: "وصلت بياناتك: \(summary). تطبيقها يستبدل مفاتيح API الحالية هنا، والاشتراكات الموجودة لا تُكرَّر.")
                    } icon: {
                        Image(systemName: "iphone.and.arrow.forward")
                    }
                    HStack(spacing: 16) {
                        Button {
                            receiver.apply(context: modelContext)
                            onFinished?()
                        } label: {
                            Text(verbatim: "تطبيق البيانات")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.white)
                        .foregroundStyle(.black)
                        Button {
                            receiver.cancelPending()
                        } label: {
                            Text(verbatim: "رفض")
                        }
                        .buttonStyle(.bordered)
                    }
                case .done(let message):
                    Label {
                        Text(verbatim: message)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    Button {
                        JULLAppCloser.close()
                    } label: {
                        Text(verbatim: "إغلاق التطبيق")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.black)
                case .failed(let message):
                    Label {
                        Text(verbatim: message)
                    } icon: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.red)
                    }
                    Button {
                        receiver.start()
                    } label: {
                        Text(verbatim: "حاول مرة أخرى")
                    }
                    .buttonStyle(.bordered)
                }
            }
            .onDisappear { receiver.stop() }
        }
    }
#endif

// MARK: - Sender (iPhone)

#if os(iOS)
    @MainActor
    final class JULLTransferSender: ObservableObject {
        enum State: Equatable {
            case idle
            case scanning
            case sending
            case done
            case failed(String)
        }

        @Published var state: State = .idle
        private var browser: NWBrowser?
        private var connection: NWConnection?
        private var timeoutTask: Task<Void, Never>?

        func handleScanned(_ text: String, payload: JULLTransferPayload) {
            guard let data = text.data(using: .utf8),
                  let invitation = try? JSONDecoder().decode(JULLTransferInvitation.self, from: data),
                  let publicRaw = Data(base64Encoded: invitation.publicKey),
                  let recipient = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicRaw)
            else {
                state = .failed("هذا الرمز ليس رمز نقل JULL. امسح الرمز الظاهر على Apple TV.")
                return
            }
            state = .sending
            let browser = NWBrowser(
                for: .bonjour(type: JULLTransferCrypto.serviceType, domain: nil),
                using: .tcp
            )
            self.browser = browser
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self else { return }
                for result in results {
                    if case .service(let name, _, _, _) = result.endpoint, name == invitation.service {
                        Task { @MainActor in
                            self.connect(to: result.endpoint, payload: payload, recipient: recipient)
                        }
                        return
                    }
                }
            }
            browser.start(queue: .main)
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(25))
                guard let self, self.state == .sending else { return }
                self.cleanup()
                self.state = .failed("لم أجد Apple TV على الشبكة. تأكد أن الجهازين على نفس الواي فاي وأن الاستقبال ما زال ظاهراً، ثم حاول مرة أخرى.")
            }
        }

        private func connect(to endpoint: NWEndpoint, payload: JULLTransferPayload, recipient: Curve25519.KeyAgreement.PublicKey) {
            guard connection == nil else { return }
            browser?.cancel()
            browser = nil
            let connection = NWConnection(to: endpoint, using: .tcp)
            self.connection = connection
            connection.stateUpdateHandler = { [weak self] connectionState in
                guard let self else { return }
                Task { @MainActor in
                    switch connectionState {
                    case .ready:
                        do {
                            let sealed = try JULLTransferCrypto.seal(payload, to: recipient)
                            connection.send(content: JULLTransferCrypto.framed(sealed), completion: .contentProcessed { error in
                                Task { @MainActor in
                                    self.cleanup()
                                    self.state = error == nil
                                        ? .done
                                        : .failed("تعذّر الإرسال، حاول مرة أخرى.")
                                }
                            })
                        } catch {
                            self.cleanup()
                            self.state = .failed("تعذّر تجهيز البيانات المشفرة.")
                        }
                    case .failed:
                        self.cleanup()
                        self.state = .failed("تعذّر الاتصال بـApple TV على الشبكة المحلية.")
                    default:
                        break
                    }
                }
            }
            connection.start(queue: .main)
        }

        func reset() {
            cleanup()
            state = .idle
        }

        private func cleanup() {
            timeoutTask?.cancel()
            timeoutTask = nil
            browser?.cancel()
            browser = nil
            connection?.cancel()
            connection = nil
        }
    }

    struct JULLTransferSenderView: View {
        let payload: JULLTransferPayload
        @StateObject private var sender = JULLTransferSender()
        @State private var showScanner = false

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: "إرسال بياناتي إلى Apple TV")
                    .font(.headline)
                Text(verbatim: "ينقل مفاتيح API واشتراكاتك (\(payload.summary)) مشفّرة داخل شبكتك المحلية فقط، دون أي خادم. على Apple TV افتح الإعدادات ثم مفاتيح API ثم «بدء الاستقبال»، ثم امسح الرمز الظاهر هناك.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                switch sender.state {
                case .idle, .scanning:
                    Button {
                        showScanner = true
                    } label: {
                        Label {
                            Text(verbatim: "مسح رمز Apple TV وإرسال بياناتي")
                        } icon: {
                            Image(systemName: "qrcode.viewfinder")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.black)
                case .sending:
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(verbatim: "جارٍ الإرسال المشفّر إلى Apple TV…")
                    }
                case .done:
                    Label {
                        Text(verbatim: "أُرسلت بياناتك. أكّد التطبيق على شاشة Apple TV بالريموت.")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    Button {
                        sender.reset()
                    } label: {
                        Text(verbatim: "إرسال مرة أخرى")
                    }
                    .buttonStyle(.borderless)
                case .failed(let message):
                    Label {
                        Text(verbatim: message)
                    } icon: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.red)
                    }
                    .font(.caption)
                    Button {
                        sender.reset()
                    } label: {
                        Text(verbatim: "حاول مرة أخرى")
                    }
                    .buttonStyle(.borderless)
                }
            }
            .fullScreenCover(isPresented: $showScanner) {
                ZStack {
                    JULLQRScannerView { text in
                        showScanner = false
                        sender.handleScanned(text, payload: payload)
                    }
                    .ignoresSafeArea()
                    // إطار توجيه ممركز في منتصف الشاشة تماماً.
                    RoundedRectangle(cornerRadius: 24)
                        .strokeBorder(.white, lineWidth: 3)
                        .frame(width: 280, height: 280)
                        .allowsHitTesting(false)
                    VStack {
                        Text(verbatim: "وجّه الكاميرا إلى الرمز على Apple TV")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(.top, 24)
                        Spacer()
                        Button {
                            showScanner = false
                        } label: {
                            Text(verbatim: "إلغاء المسح")
                                .font(.headline)
                                .padding(.horizontal, 28)
                                .padding(.vertical, 14)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.white)
                        .foregroundStyle(.black)
                        .padding(.bottom, 36)
                    }
                }
                .background(.black)
            }
        }
    }

    /// Minimal QR scanner. Camera access is requested by the system prompt
    /// (NSCameraUsageDescription); denial surfaces as a black preview, so we
    /// check authorization first and explain instead.
    struct JULLQRScannerView: UIViewControllerRepresentable {
        let onScan: (String) -> Void

        func makeUIViewController(context: Context) -> UIViewController {
            let controller = JULLScannerViewController()
            controller.view.backgroundColor = .black
            let label = UILabel()
            label.text = "وجّه الكاميرا إلى الرمز على Apple TV"
            label.textColor = .white
            label.textAlignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            controller.view.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: controller.view.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: controller.view.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 16),
                label.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -16),
            ])
            context.coordinator.start(in: controller, label: label)
            return controller
        }

        func updateUIViewController(_: UIViewController, context _: Context) {}

        func makeCoordinator() -> Coordinator {
            Coordinator(onScan: onScan)
        }

        final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
            let onScan: (String) -> Void
            private var session: AVCaptureSession?
            private var didScan = false

            init(onScan: @escaping (String) -> Void) {
                self.onScan = onScan
            }

            func start(in controller: UIViewController, label: UILabel) {
                switch AVCaptureDevice.authorizationStatus(for: .video) {
                case .authorized:
                    configure(in: controller, label: label)
                case .notDetermined:
                    AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                        DispatchQueue.main.async {
                            if granted {
                                self?.configure(in: controller, label: label)
                            } else {
                                label.text = "اسمح للكاميرا من إعدادات الآيفون لمسح رمز Apple TV"
                            }
                        }
                    }
                default:
                    label.text = "اسمح للكاميرا من إعدادات الآيفون لمسح رمز Apple TV"
                }
            }

            private func configure(in controller: UIViewController, label: UILabel) {
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device)
                else {
                    label.text = "الكاميرا غير متاحة على هذا الجهاز"
                    return
                }
                let session = AVCaptureSession()
                let output = AVCaptureMetadataOutput()
                guard session.canAddInput(input), session.canAddOutput(output) else { return }
                session.addInput(input)
                session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main)
                output.metadataObjectTypes = [.qr]
                let preview = AVCaptureVideoPreviewLayer(session: session)
                preview.videoGravity = .resizeAspectFill
                // الإطار يتبع تخطيط الشاشة الكاملة في viewDidLayoutSubviews،
                // لا حدود لحظة الإنشاء التي كانت تنزل بالكاميرا تحت.
                if let scanner = controller as? JULLScannerViewController {
                    scanner.previewLayer = preview
                }
                preview.frame = controller.view.bounds
                controller.view.layer.insertSublayer(preview, at: 0)
                self.session = session
                DispatchQueue.global(qos: .userInitiated).async {
                    session.startRunning()
                }
            }

            func metadataOutput(
                _: AVCaptureMetadataOutput,
                didOutput metadataObjects: [AVMetadataObject],
                from _: AVCaptureConnection
            ) {
                guard !didScan,
                      let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                      let value = object.stringValue
                else { return }
                didScan = true
                session?.stopRunning()
                onScan(value)
            }
        }
    }

    /// شاشة مسح كاملة: طبقة المعاينة تملأ الشاشة وتُعاد مقاساتها مع كل تخطيط.
    final class JULLScannerViewController: UIViewController {
        var previewLayer: AVCaptureVideoPreviewLayer? {
            didSet { view.setNeedsLayout() }
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }
    }
#endif
