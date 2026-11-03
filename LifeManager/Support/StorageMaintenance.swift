import Foundation

/// 只清理可再生缓存和超过一天、且数据库已无引用的照片。
/// 保留短时间内新写入的照片，避免和保存事务交错时误删。
enum StorageMaintenance {
    typealias Report = StorageCleanup.Report
    static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MyDays", isDirectory: true)
    }
    static func inspect(references: Set<String>, clear: Bool = false) async -> Report {
        let cache = cacheDirectory, photos = ImageStore.mealsDirectory
        // URLCache 的磁盘计数可能包含清空后仍保留的索引分配，不能当作可回收字节。
        let responseBytes = Int64(URLCache.shared.currentMemoryUsage)
        if clear { URLCache.shared.removeAllCachedResponses() }
        return await Task.detached(priority: .utility) {
            var report = StorageCleanup.process(cache: cache, photos: photos, references: references, clear: clear)
            report.cacheBytes += clear ? max(0, responseBytes - Int64(URLCache.shared.currentMemoryUsage)) : responseBytes
            return report
        }.value
    }


    static let explanation = """
    照片：拍照或选图后先在内存中缩至最长边 1024 像素；点击「保存」才以 JPEG 写入本机 App 的 Documents/Meals，餐前和餐后各一张。不自动保存到系统相册。取消新增不留照片；编辑时删除或换图，保存成功后才清理旧图。删除一餐会同时删除两张照片；原相册里的图片不受影响。

    AI：只有点击识别才把所选图片和文字发送给设置中的 AI 服务商。餐前餐后对比同时发送两张；定位和价格不发送。返回的食物明细、营养数值和分析说明随本餐保存在本机。清缓存不能删除服务商端已接收的数据。

    日程截图：仅用于本次 AI 解析，不保存为照片附件。草稿确认导入后保存为日程；关闭未导入的草稿不入库。

    AI 对话：聊天文字和附件保存在本机数据库，可在 AI 对话页清空。发送时携带最近相关文字对话；普通对话不附加日程、用药或饮食上下文，切换执行指令时会附加相关应用信息。清缓存保留聊天记录。

    本地数据：日程、饮食、地点、价格、用药及服药记录使用本机数据库；API Key 和邮箱密码在钥匙串。健康数据来自系统健康 App。照片属于记录附件，可能随系统设备备份保存；删除 App 可能丢失本地记录。

    清理范围：可再生的网络缓存、自有缓存目录，以及数据库没有引用且已超过 24 小时的残留照片。近期残留暂时保留，以避免误删正在保存的文件。已保存餐食的照片、数据库、设置和钥匙串不会被清除。系统可能保留少量网络缓存索引，不计入可清理空间。缩略图目前只临时加载到内存，无需额外删除；离开页面后由系统回收。
    """
}
