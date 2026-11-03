import SwiftUI
import PhotosUI

/// 每个照片位独立管理载入与相机生命周期；取消后忽略旧结果。
struct MealPhotoInput: View {
    @Binding var image: UIImage?
    @Binding var changed: Bool
    @Binding var processing: Bool
    var isAfter = false
    var onChange: () -> Void

    @State private var photoItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var pendingCameraImage: UIImage?
    @State private var work: Task<Void, Never>?
    @State private var revision = UUID()
    @State private var errorText: String?

    var body: some View {
        VStack(spacing: 10) {
            if processing { ProgressView("处理照片…") }
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                HStack {
                    if canUseCamera {
                        Button { presentCamera() } label: { Label(isAfter ? "重拍餐后" : "重拍", systemImage: "camera") }
                    }
                    PhotosPicker(selection: $photoItem, matching: .images) { Text("换一张") }
                    Spacer()
                    Button(role: .destructive) {
                        cancel(); self.image = nil; photoItem = nil; changed = true; onChange()
                    } label: { Label(isAfter ? "删除餐后照片" : "删除照片", systemImage: "trash") }
                }
                .font(.footnote).buttonStyle(.borderless)
            } else {
                HStack {
                    if canUseCamera {
                        Button { presentCamera() } label: { Label(isAfter ? "拍餐后照" : "拍照", systemImage: "camera.fill") }
                            .buttonStyle(.borderedProminent)
                    }
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label(isAfter ? "选择餐后照片" : "从相册选择", systemImage: "photo.on.rectangle")
                    }.buttonStyle(.bordered)
                    Spacer()
                }
            }
            if let errorText { Text(errorText).font(.caption).foregroundStyle(.red) }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }; cancel(); onChange()
            let token = revision; processing = true
            work = Task {
                defer { if token == revision { processing = false } }
                do {
                    guard let data = try await item.loadTransferable(type: Data.self) else { throw CocoaError(.fileReadCorruptFile) }
                    let picked = await Task.detached(priority: .userInitiated) { () -> UIImage? in
                        guard let decoded = UIImage(data: data) else { return nil }
                        return ImageStore.downscale(decoded)
                    }.value
                    guard !Task.isCancelled, token == revision else { return }
                    guard let picked else { throw CocoaError(.fileReadCorruptFile) }
                    image = picked; changed = true; errorText = nil; onChange()
                } catch { if !Task.isCancelled, token == revision { errorText = "无法读取照片，请重试。" } }
            }
        }
        .fullScreenCover(isPresented: $showCamera, onDismiss: finishCapture) { cameraContent }
        .onDisappear { cancel() }
    }

    private func cancel() { work?.cancel(); work = nil; revision = UUID(); processing = false }
    private func presentCamera() { cancel(); onChange(); pendingCameraImage = nil; showCamera = true }
    private func finishCapture() {
        guard let captured = pendingCameraImage else { return }; pendingCameraImage = nil
        cancel(); let token = revision; processing = true
        work = Task {
            let prepared = await ImageStore.prepared(captured)
            guard !Task.isCancelled, token == revision else { return }
            image = prepared; changed = true; processing = false; errorText = nil; onChange()
        }
    }
    private var canUseCamera: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-uitest-camera") { return true }
        #endif
        return UIImagePickerController.isSourceTypeAvailable(.camera)
    }
    @ViewBuilder private var cameraContent: some View {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-uitest-camera") {
            VStack(spacing: 30) {
                Text("模拟器测试相机")
                Button("模拟拍照") {
                    let format = UIGraphicsImageRendererFormat(); format.scale = 1
                    pendingCameraImage = UIGraphicsImageRenderer(size: CGSize(width: 2400, height: 1800), format: format).image { context in
                        UIColor.systemOrange.setFill(); context.fill(CGRect(x: 0, y: 0, width: 2400, height: 1800))
                    }; showCamera = false
                }
                Button("取消拍照") { showCamera = false }
            }
        } else { realCamera }
        #else
        realCamera
        #endif
    }
    private var realCamera: some View {
        CameraPicker(onCapture: { pendingCameraImage = $0; showCamera = false }, onCancel: { showCamera = false }).ignoresSafeArea()
    }
}
