import SwiftUI
import UIKit
import ImageIO

// MARK: - 餐食照片存储

enum ImageStore {
    static var mealsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("Meals", isDirectory: true)
    }

    @discardableResult
    static func save(_ image: UIImage) -> String? {
        let name = "\(UUID().uuidString).jpg"
        guard let data = image.jpegData(compressionQuality: 0.75) else { return nil }
        do {
            try FileManager.default.createDirectory(at: mealsDirectory, withIntermediateDirectories: true)
            try data.write(to: mealsDirectory.appendingPathComponent(name), options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    static func load(_ name: String) -> UIImage? {
        UIImage(contentsOfFile: mealsDirectory.appendingPathComponent(name).path)
    }

    static func delete(_ name: String) {
        try? FileManager.default.removeItem(at: mealsDirectory.appendingPathComponent(name))
    }

    static func prepared(_ image: UIImage) async -> UIImage {
        await Task.detached(priority: .userInitiated) { downscale(image) }.value
    }

    static func loadAsync(_ name: String, maxDimension: Int = 1024) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            let url = mealsDirectory.appendingPathComponent(name)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxDimension,
                    kCGImageSourceShouldCacheImmediately: true,
                  ] as CFDictionary) else { return nil }
            return UIImage(cgImage: cgImage)
        }.value
    }

    static func saveAsync(_ image: UIImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            guard let name = save(downscale(image)) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return name
        }.value
    }

    static func deleteAsync(_ name: String) {
        Task.detached(priority: .utility) { delete(name) }
    }

    /// 限制图片最大边长,降低上传体积
    static func downscale(_ image: UIImage, maxDimension: CGFloat = 1024) -> UIImage {
        let size = image.size
        let maxSide = max(size.width, size.height)
        guard maxSide * image.scale > maxDimension, maxSide > 0 else { return image }
        let scale = maxDimension / maxSide
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}

// MARK: - 相机

struct CameraPicker: UIViewControllerRepresentable {
    var onCapture: (UIImage) -> Void
    var onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            // 先退出相机，缩图由调用方在 onDismiss 后后台处理。
            if let image = info[.originalImage] as? UIImage { parent.onCapture(image) }
            else { parent.onCancel() }
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.onCancel() }
    }
}

struct MealPhotoThumbnail: View {
    let fileName: String?
    let fallbackIcon: String
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: fallbackIcon).font(.title3).foregroundStyle(Theme.intake)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.intake.opacity(0.1))
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .task(id: fileName) {
            image = nil
            if let fileName {
                let loaded = await ImageStore.loadAsync(fileName, maxDimension: 180)
                if !Task.isCancelled { image = loaded }
            }
        }
    }
}
