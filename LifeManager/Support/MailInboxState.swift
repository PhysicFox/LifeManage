import Foundation

/// 成功的账号替换其结果；失败的账号保留上次结果；已删除账号移除。
enum MailInboxState {
    static func merging(previous: [FetchedMail], fetched: [FetchedMail],
                        successfulAccounts: Set<UUID>, activeAccounts: Set<UUID>) -> [FetchedMail] {
        var byID: [String: FetchedMail] = [:]
        for mail in previous where activeAccounts.contains(mail.accountID) && !successfulAccounts.contains(mail.accountID) {
            byID[mail.id] = mail
        }
        for mail in fetched where activeAccounts.contains(mail.accountID) { byID[mail.id] = mail }
        return byID.values.sorted {
            let left = $0.date ?? .distantPast, right = $1.date ?? .distantPast
            return left == right ? $0.id < $1.id : left > right
        }
    }
}
