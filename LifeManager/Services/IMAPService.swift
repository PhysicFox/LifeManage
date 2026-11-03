import Foundation
import CoreFoundation
import Network

// MARK: - 错误

enum IMAPError: LocalizedError {
    case badURL
    case connectionFailed(String)
    case tlsFailed
    case connectionClosed
    case timeout
    case serverRejected(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "IMAP 服务器地址无效"
        case .connectionFailed(let s): return "无法连接服务器:\(s)"
        case .tlsFailed: return "SSL/TLS 连接失败"
        case .connectionClosed: return "服务器断开了连接"
        case .timeout: return "连接超时,请检查服务器地址与网络"
        case .serverRejected(let s): return "服务器拒绝:\(s.prefix(160))"
        }
    }
}

// MARK: - 配置与结果

struct IMAPAccountConfig {
    let host: String
    let port: Int
    let username: String
    let password: String
}

struct FetchedMail: Identifiable {
    var id: String { "\(accountID)-\(uid)" }
    let accountID: UUID
    let accountName: String
    let uid: Int
    var messageID: String
    var fromName: String
    var fromAddress: String
    var subject: String
    var date: Date?
    var isSeen: Bool
    var snippet: String
}

// MARK: - IMAP 客户端(最小实现:登录 → INBOX → 拉取最近邮件)

final class IMAPClient: @unchecked Sendable {
    private let config: IMAPAccountConfig
    private let accountID: UUID
    private let accountName: String

    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "com.lifemanager.imap")
    private var buffer = Data()
    private var tagCounter = 0

    init(config: IMAPAccountConfig, accountID: UUID, accountName: String) {
        self.config = config
        self.accountID = accountID
        self.accountName = accountName
    }

    // MARK: 对外入口

    /// 连接并拉取最近邮件(整体 90 秒限时;超时自动断开)
    func fetchRecent(days: Int = 5, limit: Int = 80) async throws -> [FetchedMail] {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-uitest-mail-fixture"), config.host == "mail-fixture.invalid" {
            return try await fixtureMessages()
        }
        #endif
        return try await withTimeout(seconds: 90, onTimeout: { [weak self] in self?.disconnect() }) {
            try await self.fetchRecentImpl(days: days, limit: limit)
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private static let fixtureLock = NSLock()
    private static var fixtureCall = 0
    private func fixtureMessages() async throws -> [FetchedMail] {
        let call = Self.fixtureLock.withLock { Self.fixtureCall += 1; return Self.fixtureCall }
        try await Task.sleep(nanoseconds: 800_000_000)
        if call == 2 { throw CancellationError() }
        return [
            FetchedMail(accountID: accountID, accountName: accountName, uid: 1, messageID: "fixture-1",
                        fromName: "教务处", fromAddress: "office@example.invalid", subject: "测试学费缴费通知", date: Date(),
                        isSeen: false, snippet: "请按时缴费"),
            FetchedMail(accountID: accountID, accountName: accountName, uid: 2, messageID: "fixture-2",
                        fromName: "测试商城", fromAddress: "shop@example.invalid", subject: "测试优惠券推广", date: Date(),
                        isSeen: false, snippet: "测试广告"),
        ]
    }
    #endif

    private func fetchRecentImpl(days: Int, limit: Int) async throws -> [FetchedMail] {
        try await connect()
        defer { disconnect() }

        let loginReply = try await sendCommand(tagged: try Self.loginCommand(user: config.username, password: config.password))
        guard Self.isOK(loginReply) else {
            throw IMAPError.serverRejected(Self.errorText(loginReply) ?? "用户名或授权码错误(注意:163/QQ 需使用授权码而非登录密码)")
        }

        let selectReply = try await sendCommand(tagged: "SELECT INBOX")
        guard Self.isOK(selectReply) else {
            throw IMAPError.serverRejected(Self.errorText(selectReply) ?? "无法打开收件箱")
        }

        // 最近 N 天的 UID
        let since = Self.imapDateString(Date().addingDays(-max(1, days)))
        let searchReply = try await sendCommand(tagged: "UID SEARCH SINCE \(since)")
        guard Self.isOK(searchReply) else { throw IMAPError.serverRejected(Self.errorText(searchReply) ?? "搜索邮件失败") }
        var uids = IMAPParser.parseSearchUIDs(searchReply.data)
        guard !uids.isEmpty else { return [] }
        if uids.count > limit {
            uids = Array(uids.suffix(limit))
        }

        // 拉取信封 + 摘要(UID 可能不连续,用逗号集合)
        let set = uids.map(String.init).joined(separator: ",")
        let fetchReply = try await sendCommand(tagged: "UID FETCH \(set) (UID FLAGS INTERNALDATE ENVELOPE BODY.PEEK[TEXT]<0.768>)")
        guard Self.isOK(fetchReply) else { throw IMAPError.serverRejected(Self.errorText(fetchReply) ?? "读取邮件失败") }
        return IMAPParser.parseFetchResponse(fetchReply.data, accountID: accountID, accountName: accountName)
    }

    /// 只验证账号能否登录(账号管理页"测试连接"用;整体 45 秒限时)
    func verify() async throws {
        try await withTimeout(seconds: 45, onTimeout: { [weak self] in self?.disconnect() }) {
            try await self.verifyImpl()
        }
    }

    private func verifyImpl() async throws {
        try await connect()
        defer { disconnect() }
        let loginReply = try await sendCommand(tagged: try Self.loginCommand(user: config.username, password: config.password))
        guard Self.isOK(loginReply) else {
            throw IMAPError.serverRejected(Self.errorText(loginReply) ?? "用户名或授权码错误")
        }
        let selectReply = try await sendCommand(tagged: "SELECT INBOX")
        guard Self.isOK(selectReply) else {
            throw IMAPError.serverRejected(Self.errorText(selectReply) ?? "无法打开收件箱")
        }
    }

    // MARK: 协议命令

    private static func loginCommand(user: String, password: String) throws -> String {
        "LOGIN \(Self.quote(user)) \(Self.quote(password))"
    }

    private static func quote(_ s: String) -> String {
        let escaped = s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func imapDateString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "dd-MMM-yyyy"
        return f.string(from: date)
    }

    /// 一条完整的 tag 响应
    struct Reply {
        let tag: String
        let data: Data
    }

    private static func isOK(_ reply: Reply) -> Bool {
        guard let text = String(data: reply.data, encoding: .utf8) ?? String(data: reply.data, encoding: .isoLatin1) else { return false }
        for line in text.components(separatedBy: "\r\n") where line.hasPrefix("\(reply.tag) ") {
            return line.uppercased().contains(" OK")
        }
        return false
    }

    private static func errorText(_ reply: Reply) -> String? {
        guard let text = String(data: reply.data, encoding: .utf8) ?? String(data: reply.data, encoding: .isoLatin1) else { return nil }
        for line in text.components(separatedBy: "\r\n") where line.hasPrefix("\(reply.tag) ") {
            return String(line.dropFirst(reply.tag.count + 1))
        }
        return nil
    }

    private static let tagPrefix = "LM"

    private func nextTag() -> String {
        tagCounter += 1
        return "\(IMAPParser.tagPrefix)\(String(format: "%03d", tagCounter))"
    }

    /// 发送一条命令并读取直到对应 tag 的响应(自动跳过 * 开头的非请求行与 literal)
    private func sendCommand(tagged body: String) async throws -> Reply {
        let tag = nextTag()
        let line = "\(tag) \(body)\r\n"
        try await send(line)
        return Reply(tag: tag, data: try await readUntilTag(tag))
    }

    // MARK: 连接管理

    private func connect() async throws {
        try Task.checkCancellation()
        guard (1...65535).contains(config.port), !config.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let port = NWEndpoint.Port(rawValue: UInt16(config.port)) else {
            throw IMAPError.badURL
        }
        let params = NWParameters.tls
        let conn = NWConnection(host: NWEndpoint.Host(config.host), port: port, using: params)
        connection = conn
        let gate = ContinuationGate()
        do {
            // 连接整体限时:不可达主机/DNS 失败要在可控时间内返回错误
            try await withTimeout(seconds: 20, onTimeout: { conn.cancel() }) {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    conn.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            if gate.tryResume() { cont.resume() }
                        case .failed(let error):
                            if gate.tryResume() { cont.resume(throwing: IMAPError.connectionFailed(error.localizedDescription)) }
                        case .cancelled:
                            if gate.tryResume() { cont.resume(throwing: IMAPError.connectionFailed("连接被取消")) }
                        default:
                            break
                        }
                    }
                    conn.start(queue: self.queue)
                }
            }
        } catch {
            conn.cancel() // 超时后取消底层连接,让挂起的回调结束,避免悬挂
            throw error
        }
        buffer.removeAll()
        // 读取服务器问候语(* OK ...)
        do {
            _ = try await withTimeout(seconds: 15, onTimeout: { conn.cancel() }) {
                try await self.waitForGreeting()
            }
        } catch {
            throw error
        }
    }

    private func waitForGreeting() async throws {
        // 等到出现第一行完整响应即可(问候行)
        _ = try await readUntilAnyLine()
    }

    private func disconnect() {
        connection?.cancel()
        connection = nil
    }

    // MARK: 收发

    private func send(_ text: String) async throws {
        guard let conn = connection else { throw IMAPError.connectionClosed }
        let payload = text.data(using: .utf8) ?? Data()
        try await withTimeout(seconds: 20, onTimeout: { conn.cancel() }) {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                conn.send(content: payload, completion: .contentProcessed { error in
                    if let error {
                        cont.resume(throwing: IMAPError.connectionFailed(error.localizedDescription))
                    } else {
                        cont.resume()
                    }
                })
            }
        }
    }

    private func receiveChunk() async throws -> Data {
        guard let conn = connection else { throw IMAPError.connectionClosed }
        return try await withCheckedThrowingContinuation { cont in
            conn.receive(minimumIncompleteLength: 1, maximumLength: 128 * 1024) { data, _, isComplete, error in
                if let error {
                    cont.resume(throwing: IMAPError.connectionFailed(error.localizedDescription))
                } else if let data, !data.isEmpty {
                    cont.resume(returning: data)
                } else if isComplete {
                    cont.resume(throwing: IMAPError.connectionClosed)
                } else {
                    cont.resume(returning: Data())
                }
            }
        }
    }

    /// 读取直到出现任意一条完整响应行(用于问候语)
    private func readUntilAnyLine() async throws -> Data {
        while true {
            if let range = buffer.range(of: Data("\r\n".utf8)) {
                let line = buffer.subdata(in: buffer.startIndex..<range.upperBound)
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                return line
            }
            let chunk = try await receiveChunk()
            guard !chunk.isEmpty else { throw IMAPError.connectionClosed }
            buffer.append(chunk)
        }
    }

    /// 读取直到 tag 行,并正确跳过 {n} literal(其中可能含有与 tag 同形的文本)
    private func readUntilTag(_ tag: String) async throws -> Data {
        var response = Data()
        while true {
            if let (line, isTagLine, consumed) = IMAPParser.nextLine(from: buffer) {
                buffer.removeSubrange(buffer.startIndex..<consumed)
                response.append(line)
                if isTagLine && line.starts(with: Data("\(tag) ".utf8)) {
                    return response
                }
            } else {
                let chunk = try await receiveChunk()
                guard !chunk.isEmpty else { throw IMAPError.connectionClosed }
                buffer.append(chunk)
            }
        }
    }

    // MARK: 超时工具

    /// 竞速超时:超时方先执行 onTimeout(通常取消底层连接,让挂起的回调结束),
    /// 再抛出超时错误,确保任务组能干净退出、不悬挂。
    private func withTimeout<T: Sendable>(
        seconds: Double,
        onTimeout: @escaping @Sendable () -> Void = {},
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: T.self) { group in
                group.addTask {
                    try Task.checkCancellation()
                    return try await operation()
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    onTimeout()
                    throw IMAPError.timeout
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else { throw IMAPError.timeout }
                return result
            }
        } onCancel: {
            onTimeout() // 取消也需终止底层连接，释放 receive/send 挂起的续体。
        }
    }

}

// MARK: - 响应解析(纯函数,可单测)

enum IMAPParser {

    static let tagPrefix = "LM"

    enum Token {
        case atom(String)
        case str(String)
        case list([Token])
    }

    /// 从 data 中取出一条"逻辑行":literal 内容原样并入,literal 后继续拼接直到真正行尾。
    /// 返回 (逻辑行字节, 是否为 tag 行, 消耗字节数)
    static func nextLine(from data: Data) -> (line: Data, isTagLine: Bool, consumed: Int)? {
        var offset = data.startIndex
        var logical = Data()
        while true {
            guard let crlfRange = data.range(of: Data("\r\n".utf8), in: offset..<data.endIndex) else {
                return nil // 还没收完整
            }
            let linePart = data.subdata(in: offset..<crlfRange.upperBound)
            logical.append(linePart)
            let consumedToEnd = crlfRange.upperBound
            // 行尾是否是 {n}(行尾带 CRLF,正则需容许)
            let lineText = String(data: linePart, encoding: .utf8) ?? ""
            if let braceRange = lineText.range(of: #"\{(\d+)\}\s*$"#, options: .regularExpression) {
                // 匹配段可能含行尾 CRLF,用数字过滤提取长度
                let n = Int(String(lineText[braceRange].filter { $0.isNumber })) ?? 0
                let literalStart = consumedToEnd
                let literalEnd = data.index(literalStart, offsetBy: n, limitedBy: data.endIndex)
                if let literalEnd {
                    logical.append(data.subdata(in: literalStart..<literalEnd))
                    offset = literalEnd
                    // literal 之后继续找行尾
                    continue
                } else {
                    return nil // literal 未接收完整
                }
            }
            let text = String(data: logical, encoding: .utf8) ?? ""
            // tag 行形如 "LM001 OK ...";untagged 行以 "* " 或 "+ " 开头
            let afterPrefix = text.dropFirst(Self.tagPrefix.count)
            let isTag = text.hasPrefix(Self.tagPrefix)
                && afterPrefix.first?.isNumber == true
            return (logical, isTag, consumedToEnd)
        }
    }

    // MARK: 搜索响应: "* SEARCH 3 7 12" → [3,7,12]

    static func parseSearchUIDs(_ reply: Data) -> [Int] {
        guard let text = String(data: reply, encoding: .utf8) ?? String(data: reply, encoding: .isoLatin1) else { return [] }
        for line in text.components(separatedBy: "\r\n") where line.uppercased().contains("SEARCH") && line.hasPrefix("*") {
            let parts = line.split(separator: " ").dropFirst(2) // 去掉 * SEARCH
            return parts.compactMap { Int($0) }
        }
        return []
    }

    // MARK: 整个响应分词(跨行;literal 为整体 token)

    static func tokenize(_ data: Data) -> [Token] {
        var tokens: [Token] = []
        var i = data.startIndex
        let end = data.endIndex

        func ascii(_ idx: Data.Index) -> UInt8 { data[idx] }

        while i < end {
            let b = ascii(i)
            switch b {
            case 0x20, 0x0D, 0x0A, 0x09: // 空格 CR LF TAB
                i = data.index(after: i)
            case 0x28: // (
                tokens.append(.atom("("))
                i = data.index(after: i)
            case 0x29: // )
                tokens.append(.atom(")"))
                i = data.index(after: i)
            case 0x7B: // {n}\r\n literal
                guard let crlf = data.range(of: Data("\r\n".utf8), in: i..<end) else { return tokens }
                let header = String(data: data.subdata(in: i..<crlf.lowerBound), encoding: .utf8) ?? ""
                let digits = header.filter { $0.isNumber }
                guard let n = Int(digits) else { return tokens }
                let litStart = crlf.upperBound
                let litEnd = data.index(litStart, offsetBy: n, limitedBy: end) ?? end
                let literal = data.subdata(in: litStart..<litEnd)
                tokens.append(.str(String(data: literal, encoding: .utf8) ?? String(decoding: literal, as: UTF8.self)))
                i = litEnd
            case 0x22: // "..." 引号字符串
                var j = data.index(after: i)
                var bytes = Data()
                var closed = false
                while j < end {
                    let c = ascii(j)
                    if c == 0x5C, j < data.index(before: end) { // 反斜杠转义
                        bytes.append(ascii(data.index(after: j)))
                        j = data.index(j, offsetBy: 2)
                    } else if c == 0x22 {
                        j = data.index(after: j)
                        closed = true
                        break
                    } else {
                        bytes.append(c)
                        j = data.index(after: j)
                    }
                }
                _ = closed
                tokens.append(.str(String(data: bytes, encoding: .utf8) ?? String(decoding: bytes, as: UTF8.self)))
                i = j
            default:
                // atom: 直到空格/括号/引号
                var j = i
                var bytes = Data()
                while j < end {
                    let c = ascii(j)
                    if c == 0x20 || c == 0x0D || c == 0x0A || c == 0x28 || c == 0x29 || c == 0x22 || c == 0x7B { break }
                    bytes.append(c)
                    j = data.index(after: j)
                }
                if !bytes.isEmpty {
                    tokens.append(.atom(String(decoding: bytes, as: UTF8.self)))
                }
                i = j
            }
        }
        return tokens
    }

    /// 把 token 流组装成嵌套列表(把 "(" ")" 配对)
    static func nest(_ tokens: [Token]) -> [Token] {
        var stack: [[Token]] = [[]]
        for token in tokens {
            switch token {
            case .atom("("):
                stack.append([])
            case .atom(")"):
                if stack.count > 1 {
                    let done = stack.removeLast()
                    stack[stack.count - 1].append(.list(done))
                } else {
                    stack[0].append(.atom(")")) // 防御:多余右括号
                }
            default:
                stack[stack.count - 1].append(token)
            }
        }
        return stack[0]
    }

    // MARK: FETCH 响应 → 邮件列表

    static func parseFetchResponse(_ reply: Data, accountID: UUID, accountName: String) -> [FetchedMail] {
        let tokens = nest(tokenize(reply))
        var mails: [FetchedMail] = []

        func flattenList(_ t: Token) -> [Token]? {
            if case .list(let items) = t { return items }
            return nil
        }
        func stringValue(_ t: Token?) -> String? {
            guard let t else { return nil }
            switch t {
            case .str(let s): return s
            case .atom(let a): return a == "NIL" ? nil : a
            case .list: return nil
            }
        }

        for index in tokens.indices {
            guard case .atom(let word) = tokens[index], word == "FETCH" else { continue }
            guard index + 1 < tokens.count, let items = flattenList(tokens[index + 1]) else { continue }

            var uid = 0
            var flags: [String] = []
            var internalDate: Date?
            var envelope: [Token]?
            var snippetData: String?

            var k = 0
            while k < items.count {
                guard case .atom(let key) = items[k] else { k += 1; continue }
                let upper = key.uppercased()
                let value = k + 1 < items.count ? items[k + 1] : nil
                switch true {
                case upper == "UID":
                    uid = Int(stringValue(value) ?? "") ?? 0
                case upper == "FLAGS":
                    if let list = flattenList(value ?? .atom("")) {
                        flags = list.compactMap { stringValue($0) }
                    }
                case upper == "INTERNALDATE":
                    if let s = stringValue(value) {
                        internalDate = Self.parseInternalDate(s)
                    }
                case upper == "ENVELOPE":
                    envelope = flattenList(value ?? .atom(""))
                case upper.hasPrefix("BODY"):
                    snippetData = stringValue(value)
                default:
                    break
                }
                k += 2
            }

            guard uid > 0, let env = envelope, env.count >= 3 else { continue }

            let subject = decodeRFC2047(stringValue(env[1]) ?? "")

            // From 是地址列表,取第一个地址结构 [personal, adl, mailbox, host]
            var fromName = ""
            var fromAddress = ""
            if let fromList = flattenList(env[2]), let firstAddr = flattenList(fromList.first ?? .atom("")), firstAddr.count >= 4 {
                let personal = stringValue(firstAddr[0]) ?? ""
                let mailbox = stringValue(firstAddr[2]) ?? ""
                let host = stringValue(firstAddr[3]) ?? ""
                fromName = decodeRFC2047(personal)
                if !mailbox.isEmpty {
                    fromAddress = "\(mailbox)@\(host)"
                }
                if fromName.isEmpty { fromName = mailbox }
            }

            let messageID = stringValue(env.count > 9 ? env[9] : nil) ?? ""

            var snippet = ""
            if let raw = snippetData {
                snippet = extractPlainText(raw)
            }

            mails.append(FetchedMail(
                accountID: accountID,
                accountName: accountName,
                uid: uid,
                messageID: messageID,
                fromName: fromName,
                fromAddress: fromAddress,
                subject: subject,
                date: internalDate,
                isSeen: flags.contains { $0.uppercased() == "\\SEEN" },
                snippet: snippet
            ))
        }
        return mails.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// INTERNALDATE "03-Nov-2026 14:02:31 +0800"
    static func parseInternalDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "dd-MMM-yyyy HH:mm:ss Z"
        return f.date(from: s)
    }

    // MARK: RFC 2047 编码词解码 (=?gbk?B?...?=)

    static func decodeRFC2047(_ input: String) -> String {
        guard input.contains("=?") else { return input }
        let pattern = #"=\?([^?]+)\?([BbQq])\?([^?]*)\?="#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return input }
        let ns = input as NSString
        var result = ""
        var cursor = 0
        var lastWasEncoded = false
        for match in regex.matches(in: input, range: NSRange(location: 0, length: ns.length)) {
            let gap = NSRange(location: cursor, length: match.range.location - cursor)
            if gap.length > 0, !(lastWasEncoded && isWhitespaceOnly(ns.substring(with: gap))) {
                result += ns.substring(with: gap)
            }
            let charset = ns.substring(with: match.range(at: 1)).lowercased()
            let encoding = ns.substring(with: match.range(at: 2)).uppercased()
            let payload = ns.substring(with: match.range(at: 3))
            result += decodeEncodedWord(charset: charset, encoding: encoding, payload: payload)
            cursor = match.range.upperBound
            lastWasEncoded = true
        }
        if cursor < ns.length {
            result += ns.substring(from: cursor)
        }
        return result
    }

    private static func isWhitespaceOnly(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func decodeEncodedWord(charset: String, encoding: String, payload: String) -> String {
        var data: Data?
        switch encoding {
        case "B":
            data = Data(base64Encoded: payload)
        case "Q":
            // Q 编码:_ 表示空格,=XX 十六进制
            let replaced = payload.replacingOccurrences(of: "_", with: " ")
            data = Self.decodeQuotedPrintable(replaced)
        default:
            return payload
        }
        guard let data else { return payload }
        return string(from: data, charset: charset) ?? payload
    }

    /// 按字符集把字节转成字符串(GB2312/GBK/GB18030 均按 GB18030 解码)
    static func string(from data: Data, charset: String) -> String? {
        let cs = charset.lowercased()
        if cs.contains("utf-8") || cs.contains("utf8") {
            return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        }
        if cs.contains("gb") { // gb2312 / gbk / gb18030
            // kCFStringEncodingGB_18030_2000 = 0x0631(CFString.h 定义值)
            let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(0x0631)))
            return String(data: data, encoding: encoding) ?? String(decoding: data, as: UTF8.self)
        }
        if cs.contains("iso-8859") || cs.contains("latin") || cs.contains("ascii") || cs.contains("us-ascii") {
            return String(data: data, encoding: .isoLatin1)
        }
        // 未知编码:先试 UTF-8,再 Latin1
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    static func decodeQuotedPrintable(_ s: String) -> Data? {
        var bytes = Data()
        let chars = Array(s.utf8)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == 0x3D, i + 2 < chars.count, // '='
               let hi = hexValue(Character(UnicodeScalar(chars[i + 1]))),
               let lo = hexValue(Character(UnicodeScalar(chars[i + 2]))) {
                bytes.append(UInt8(hi * 16 + lo))
                i += 3
            } else {
                bytes.append(c)
                i += 1
            }
        }
        return bytes
    }

    private static func hexValue(_ c: Character) -> Int? {
        c.hexDigitValue
    }

    // MARK: 从 TEXT 片段提取可读摘要(尽力而为)

    static func extractPlainText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // 先统一换行再切分(避免 \r\n 被拆成两个分隔符产生空行)
        let normalized = trimmed
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        // 情况一:multipart → 找第一个 boundary,取其后的第一个纯文本 part
        var boundary: String?
        for line in lines.prefix(12) {
            let lower = line.lowercased()
            if lower.contains("boundary=") {
                if let q = line.range(of: "\"") , let q2 = line.range(of: "\"", range: q.upperBound..<line.endIndex) {
                    boundary = String(line[q.upperBound..<q2.lowerBound])
                } else if let eq = line.range(of: "boundary=") {
                    let rest = line[eq.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " ;\t"))
                    boundary = String(rest.split(separator: ";").first ?? "")
                }
                if boundary != nil { break }
            }
        }
        // 兜底:头部没有 boundary= 时,若首行形如 "--XXX" 则视为 MIME 分隔符
        if boundary == nil, let first = lines.first {
            let t = first.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("--"), t.count > 2,
               t.dropFirst(2).allSatisfy({ $0.isLetter || $0.isNumber || "()+_,-./:=?".contains($0) }) {
                boundary = String(t.dropFirst(2))
            }
        }

        var contentLines: [String] = []
        var declaredCharset = "utf-8"
        var declaredEncoding = ""

        if let boundary {
            let marker = "--\(boundary)"
            guard let firstBound = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(marker) }) else { return "" }
            // part 头部
            var idx = lines.index(after: firstBound)
            var partHeaderEnd = idx
            while idx < lines.count, !lines[idx].trimmingCharacters(in: .whitespaces).isEmpty {
                let lower = lines[idx].lowercased()
                if lower.contains("charset=") {
                    declaredCharset = Self.charsetParam(from: lines[idx])
                }
                if lower.contains("content-transfer-encoding:") {
                    declaredEncoding = lower.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? ""
                }
                partHeaderEnd = lines.index(after: idx)
                idx = lines.index(after: idx)
            }
            // part 正文到下一个 boundary
            var body: [String] = []
            var j = partHeaderEnd
            while j < lines.count {
                if lines[j].trimmingCharacters(in: .whitespaces).hasPrefix(marker) { break }
                body.append(lines[j])
                j = lines.index(after: j)
            }
            contentLines = body
        } else {
            // 单部分:跳过头到空行
            var j = 0
            while j < lines.count, !lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
                let lower = lines[j].lowercased()
                if lower.contains("charset=") { declaredCharset = Self.charsetParam(from: lines[j]) }
                if lower.contains("content-transfer-encoding:") {
                    declaredEncoding = lower.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? ""
                }
                j += 1
            }
            // 无空行分隔时 j 会到达末尾,越界防护
            let bodyStart = min(j + 1, lines.count)
            contentLines = Array(lines[bodyStart...])
            if contentLines.isEmpty { contentLines = lines }
        }

        let bodyText = contentLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bodyText.isEmpty else { return "" }

        // 解码传输编码
        var output: String
        if declaredEncoding.contains("base64") {
            var clean = bodyText.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
            // 截断 padding 之后的垃圾内容
            if let doublePad = clean.range(of: "==") {
                clean = String(clean[..<doublePad.upperBound])
            } else if let singlePad = clean.range(of: "=") {
                clean = String(clean[..<singlePad.upperBound])
            }
            guard let data = Data(base64Encoded: clean.prefix(4096).description), // 只解前 3KB 左右,避免畸形
                  let decoded = string(from: data, charset: declaredCharset) else { return "" }
            output = decoded
        } else if declaredEncoding.contains("quoted-printable") {
            guard let data = decodeQuotedPrintable(String(bodyText.prefix(4096))),
                  let decoded = string(from: data, charset: declaredCharset) else { return "" }
            output = decoded
        } else {
            guard let data = bodyText.prefix(2048).data(using: .utf8),
                  let decoded = string(from: data, charset: declaredCharset) else { return bodyText }
            output = decoded
        }

        // 压缩空白,去掉 HTML 标签(尽力而为)
        output = output.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        output = output
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return String(output.prefix(160))
    }

    private static func charsetParam(from line: String) -> String {
        guard let range = line.range(of: "charset=") else { return "utf-8" }
        let rest = line[range.upperBound...]
        if rest.hasPrefix("\""), let close = rest.range(of: "\"", range: rest.index(after: rest.startIndex)..<rest.endIndex) {
            return String(rest[rest.index(after: rest.startIndex)..<close.lowerBound])
        }
        return String(rest.split(separator: ";").first ?? "utf-8").trimmingCharacters(in: .whitespaces)
    }
}
