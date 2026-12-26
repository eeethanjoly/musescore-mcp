import Foundation
import Network
import Observation

/// Une petite page web servie par l'iPad : l'ordinateur du même réseau Wi-Fi y glisse ses PDF.
/// Ouverte seulement pendant que l'écran est affiché, et protégée par un code à quatre chiffres.
@MainActor @Observable
final class WiFiDrop {
    enum State: Equatable { case off, starting, ready(String), failed(String) }

    private(set) var state: State = .off
    private(set) var code = ""
    private(set) var received: [String] = []

    @ObservationIgnored var onFile: (URL, String) async -> String = { _, _ in "" }
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private let queue = DispatchQueue(label: "volti.wifi")
    @ObservationIgnored private var wrongCodes = 0
    static let port: UInt16 = 8080

    func start() {
        guard listener == nil else { return }
        state = .starting
        code = String(format: "%04d", Int.random(in: 0...9999))
        received = []
        wrongCodes = 0
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let l = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: Self.port) ?? .any)
            l.stateUpdateHandler = { [weak self] s in
                Task { @MainActor in self?.listenerChanged(s) }
            }
            l.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in self?.accept(connection) }
            }
            listener = l
            l.start(queue: queue)
        } catch {
            state = .failed("Le partage Wi-Fi n'a pas pu démarrer.")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        state = .off
    }

    private func listenerChanged(_ s: NWListener.State) {
        switch s {
        case .ready:
            if let address = Self.localAddress() {
                state = .ready("http://\(address):\(Self.port)")
            } else {
                state = .failed("Connecte l'iPad au même Wi-Fi que ton ordinateur, puis réessaie.")
            }
        case .failed:
            listener?.cancel()
            listener = nil
            state = .failed("Le partage Wi-Fi s'est arrêté. Réessaie.")
        default: break
        }
    }

    private func accept(_ connection: NWConnection) {
        let upload = WiFiUpload(connection: connection, queue: queue) { [weak self] request in
            await self?.answer(request) ?? .refuse(404, "Fermé.")
        } finished: { [weak self] file, name in
            await self?.store(file, name: name) ?? "Fermé."
        }
        upload.start()
    }

    private func answer(_ r: HTTPRequest) -> WiFiUpload.Decision {
        switch (r.method, r.path) {
        case ("GET", "/"): return .page(Self.page)
        case ("POST", "/code"), ("PUT", "/depot"):
            guard wrongCodes < 12 else { return .refuse(429, "Trop d'essais. Rouvre le partage sur l'iPad.") }
            guard r.query["code"] == code else { wrongCodes += 1; return .refuse(401, "Ce code n'est pas le bon.") }
            if r.path == "/code" { return .text("ok") }
            guard let name = r.query["nom"], !name.isEmpty else { return .refuse(400, "Nom de fichier absent.") }
            guard r.contentLength > 0 else { return .refuse(400, "Fichier vide.") }
            guard r.contentLength <= 600_000_000 else { return .refuse(413, "Fichier trop gros (600 Mo au plus).") }
            return .receive(name: String((name as NSString).lastPathComponent.prefix(180)))
        default: return .refuse(404, "Introuvable.")
        }
    }

    private func store(_ file: URL, name: String) async -> String {
        let message = await onFile(file, name)
        try? FileManager.default.removeItem(at: file)
        received.insert(name, at: 0)
        return message
    }

    /// Adresse de l'iPad sur le Wi-Fi.
    static func localAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var fallback: String?
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(p.pointee.ifa_flags)
            guard let address = p.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  flags & (IFF_UP | IFF_RUNNING) == (IFF_UP | IFF_RUNNING), flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if String(cString: p.pointee.ifa_name) == "en0" { return text }
            if !text.hasPrefix("169.254"), fallback == nil { fallback = text }
        }
        return fallback
    }

    private static let page = """
    <!DOCTYPE html><html lang="fr"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Volti</title>
    <style>
    :root{--bleu:#2a4b9b;--rouge:#d8402b;--encre:#1a1d24;--gris:#5c6270;--fond:#f3f4f7;--page:#fff;--trait:#d5d8e0}
    @media(prefers-color-scheme:dark){:root{--bleu:#9db4f5;--rouge:#ff8069;--encre:#eceef3;--gris:#a3a9b8;--fond:#14161b;--page:#1d2027;--trait:#343945}}
    *{box-sizing:border-box}body{margin:0;min-height:100vh;background:var(--fond);color:var(--encre);font:16px/1.5 system-ui,"Segoe UI",sans-serif}
    main{max-width:640px;margin:0 auto;padding:48px 24px}h1{font:600 34px/1.15 Georgia,serif;margin:0 0 8px}p{margin:0 0 24px;color:var(--gris)}
    .zone{display:block;border:2px dashed var(--trait);border-radius:14px;background:var(--page);padding:52px 24px;text-align:center;cursor:pointer}
    .zone.over,.zone:hover,.zone:focus-within{border-color:var(--bleu)}.zone strong{display:block;font-size:19px}.zone input{position:absolute;opacity:0;width:1px;height:1px}
    ul{list-style:none;margin:24px 0 0;padding:0}li{display:grid;grid-template-columns:1fr auto;gap:4px 16px;padding:12px 0;border-top:1px solid var(--trait)}
    li b{font-weight:600;overflow-wrap:anywhere}li i{font-style:normal;color:var(--gris)}li.ok i{color:var(--bleu)}li.ko i{color:var(--rouge)}
    form{display:flex;gap:8px}form input{width:9ch;font:600 24px/1 ui-monospace,Consolas,monospace;letter-spacing:.15em;color:inherit;background:var(--page);border:1px solid var(--trait);border-radius:10px;padding:12px 14px}
    button{font:inherit;font-weight:600;color:var(--page);background:var(--bleu);border:0;border-radius:10px;padding:12px 20px;cursor:pointer}[hidden]{display:none!important}:focus-visible{outline:3px solid var(--bleu);outline-offset:2px}
    </style></head><body><main><h1>Déposer des partitions</h1>
    <section id="a"><p>Entre le code affiché sur l'iPad.</p><form id="f"><input id="c" inputmode="numeric" maxlength="4" autocomplete="off" aria-label="Code" required autofocus><button>Ouvrir</button></form><p id="e" role="alert" style="color:var(--rouge);margin-top:12px"></p></section>
    <section id="b" hidden><p>Garde l'écran « Depuis un ordinateur » ouvert sur l'iPad pendant l'envoi.</p><label class="zone" id="z"><strong>Glisse tes PDF ou tes fichiers .volti ici</strong><span>ou clique pour les choisir</span><input id="i" type="file" accept=".pdf,.volti,application/pdf,image/*" multiple></label><ul id="l" aria-live="polite"></ul></section>
    </main><script>
    const $=(x)=>document.getElementById(x);let code="";
    $("f").addEventListener("submit",async(e)=>{e.preventDefault();code=$("c").value.trim();const r=await fetch("/code?code="+encodeURIComponent(code),{method:"POST"}).catch(()=>null);if(r&&r.ok){$("a").hidden=true;$("b").hidden=false}else{$("e").textContent=r?await r.text():"L'iPad ne répond pas."}});
    async function one(f){const li=document.createElement("li"),b=document.createElement("b"),i=document.createElement("i");b.textContent=f.name;i.textContent="Envoi…";li.append(b,i);$("l").prepend(li);
    try{const r=await fetch("/depot?code="+encodeURIComponent(code)+"&nom="+encodeURIComponent(f.name),{method:"PUT",body:f});const t=await r.text();li.className=r.ok?"ok":"ko";i.textContent=t}catch(e){li.className="ko";i.textContent="L'iPad ne répond plus."}}
    async function all(x){for(const f of x)await one(f)}
    $("i").addEventListener("change",(e)=>{all([...e.target.files]);e.target.value=""});
    addEventListener("dragover",(e)=>{e.preventDefault();$("z").classList.add("over")});addEventListener("dragleave",(e)=>{if(!e.relatedTarget)$("z").classList.remove("over")});
    addEventListener("drop",(e)=>{e.preventDefault();$("z").classList.remove("over");if(!$("b").hidden)all([...e.dataTransfer.files])});
    </script></body></html>
    """
}

/// Une connexion : lit l'en-tête, demande quoi faire, écrit le corps sur le disque au fur et à mesure.
private final class WiFiUpload: @unchecked Sendable {
    enum Decision: Sendable { case page(String), text(String), refuse(Int, String), receive(name: String) }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let decide: @Sendable (HTTPRequest) async -> Decision
    private let finished: @Sendable (URL, String) async -> String
    private var buffer = Data()
    private var handle: FileHandle?
    private var file: URL?
    private var name = ""
    private var remaining = 0

    init(connection: NWConnection, queue: DispatchQueue, decide: @escaping @Sendable (HTTPRequest) async -> Decision,
         finished: @escaping @Sendable (URL, String) async -> String) {
        self.connection = connection
        self.queue = queue
        self.decide = decide
        self.finished = finished
    }

    func start() {
        connection.start(queue: queue)
        // Une connexion muette ne doit pas rester ouverte.
        queue.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.handle == nil, self.buffer.isEmpty else { return }
            self.connection.cancel()
        }
        readHeader()
    }

    private func readHeader() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, done, error in
            if let data { buffer.append(data) }
            switch HTTPRequest.parse(buffer) {
            case .incomplete: if done || error != nil { connection.cancel() } else { readHeader() }
            case .invalid: reply(400, "Requête illisible.")
            case let .request(request, length):
                let rest = Data(buffer.dropFirst(length))
                Task {
                    let decision = await self.decide(request)
                    self.queue.async { self.follow(decision, request: request, start: rest) }
                }
            }
        }
    }

    private func follow(_ decision: Decision, request: HTTPRequest, start: Data) {
        switch decision {
        case let .page(html): send(HTTPRequest.response(200, html, type: "text/html; charset=utf-8"))
        case let .text(t): reply(200, t)
        case let .refuse(code, message): reply(code, message)
        case let .receive(name):
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            _ = FileManager.default.createFile(atPath: url.path, contents: nil)
            guard let h = try? FileHandle(forWritingTo: url) else { reply(400, "Plus de place sur l'iPad."); return }
            self.name = name
            file = url
            handle = h
            remaining = request.contentLength
            buffer = Data()
            write(start)
        }
    }

    private func write(_ data: Data) {
        let part = data.prefix(remaining)
        do { try handle?.write(contentsOf: part) } catch { abandon(); reply(413, "Plus de place sur l'iPad."); return }
        remaining -= part.count
        if remaining == 0 { complete() } else { readBody() }
    }

    private func readBody() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 512 * 1024) { [self] data, _, done, error in
            if let data, !data.isEmpty { write(data) }
            else if done || error != nil { abandon(); connection.cancel() }
            else { readBody() }
        }
    }

    private func complete() {
        try? handle?.close()
        handle = nil
        guard let file else { return }
        self.file = nil
        let name = name
        Task {
            let message = await self.finished(file, name)
            self.queue.async { self.reply(200, message) }
        }
    }

    private func abandon() {
        try? handle?.close()
        handle = nil
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
    }

    private func reply(_ status: Int, _ text: String) { send(HTTPRequest.response(status, text)) }

    private func send(_ data: Data) {
        connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [self] _ in
            queue.asyncAfter(deadline: .now() + 0.5) { self.connection.cancel() }
        })
    }
}
