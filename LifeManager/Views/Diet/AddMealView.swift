import SwiftUI
import SwiftData
import PhotosUI

// MARK: - 添加/编辑一餐

struct AddMealView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    var editing: MealRecord?

    @State private var mealType: MealType = .lunch
    @State private var mealDate = Date()
    @State private var note = ""
    @State private var image: UIImage?
    @State private var items: [FoodItem] = []
    @State private var advice = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var loadingExistingPhotos = false
    @State private var existingPhotosLoaded = false
    @State private var imageChanged = false
    @State private var loaded = false
    @State private var estimateTask: Task<Void, Never>?
    @State private var estimateRevision = UUID()
    @State private var processingPhoto = false
    @State private var afterImage: UIImage?
    @State private var afterImageChanged = false
    @State private var processingAfterPhoto = false
    @State private var showAfterPhoto = false
    @State private var place = ""
    @State private var latitude: Double?
    @State private var longitude: Double?
    @State private var price = ""
    @State private var usedPhotoComparison = false
    @State private var analysisNeedsUpdate = false
    @State private var showPrompt = false
    @StateObject private var location = MealLocationService()
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                mealSection
                photoSection
                placeSection
                noteSection
                estimateSection
                if errorMessage != nil { errorSection }
                // 手动添加入口始终可见(不依赖 AI 估算)
                Section {
                    Button {
                        items.append(FoodItem())
                    } label: {
                        Label("添加一项", systemImage: "plus")
                    }.disabled(isLoading)
                }
                if !items.isEmpty {
                    resultSection.disabled(isLoading)
                    totalSection
                }
                if editing != nil {
                    Section {
                        Button("删除此记录", role: .destructive) { deleteRecord() }
                    }
                }
            }
            .disabled(saving)
            .navigationTitle(editing == nil ? "记录一餐" : "编辑记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { cancelEstimate(); location.cancel(); dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                        .disabled(!hasContent || loadingExistingPhotos || processingPhoto || processingAfterPhoto || saving || !validPrice)
                }
            }
            .onAppear(perform: loadEditing)
            .task { await loadExistingPhotos() }
            .onReceive(location.$result) { result in
                guard let result else { return }
                place = result.name; latitude = result.latitude; longitude = result.longitude
            }
            .sheet(isPresented: $showPrompt) {
                NavigationStack {
                    ScrollView { Text(MealAnalysisPrompt.activeComparison).textSelection(.enabled).padding() }
                        .navigationTitle("餐前餐后 AI 提示词").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showPrompt = false } } }
                }
            }
            .onDisappear { cancelEstimate(); location.cancel() }
            .interactiveDismissDisabled(saving)
        }
    }

    // MARK: 各小节

    private var mealSection: some View {
        Section("餐次") {
            Picker("餐次", selection: $mealType) {
                ForEach(MealType.allCases, id: \.self) { t in
                    Label(t.displayName, systemImage: t.iconName).tag(t)
                }
            }
            DatePicker("时间", selection: $mealDate, displayedComponents: [.date, .hourAndMinute])
        }
    }

    @ViewBuilder
    private var photoSection: some View {
        Section("餐前照片") {
            if loadingExistingPhotos { ProgressView("载入已保存照片…") }
            MealPhotoInput(image: $image, changed: $imageChanged, processing: $processingPhoto,
                           onChange: photoDidChange)
        }
        Section {
            DisclosureGroup("餐后照片（可选）", isExpanded: $showAfterPhoto) {
                MealPhotoInput(image: $afterImage, changed: $afterImageChanged, processing: $processingAfterPhoto,
                               isAfter: true, onChange: photoDidChange)
            }
        } footer: {
            Text("可先只保存餐前照片，吃完再打开这餐添加餐后照。未估算的记录显示为「待补充摄入」。建议使用相同餐具和角度；分享、打包、续添请在文字中说明。")
        }
    }

    private var hasContent: Bool {
        !items.isEmpty || image != nil || afterImage != nil
            || (!imageChanged && editing?.imageFileName != nil)
            || (!afterImageChanged && editing?.afterImageFileName != nil)
    }
    private var validPrice: Bool { price.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || MealPrice.cents(from: price) != nil }
    private var placeSection: some View {
        Section {
            TextField("食堂／用餐地点（可手填）", text: $place).accessibilityIdentifier("mealPlaceInput")
            HStack {
                Button { location.request() } label: {
                    Label(location.locating ? "正在定位…" : "定位记食堂", systemImage: "location")
                }.disabled(location.locating)
                Spacer()
                if latitude != nil {
                    Button("移除定位", role: .destructive) { location.cancel(); latitude = nil; longitude = nil }
                }
            }.buttonStyle(.borderless)
            if let message = location.message { Text(message).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Text("价格（元）")
                TextField("可选，手动输入", text: $price).keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing).accessibilityIdentifier("mealPriceInput")
            }
            if !validPrice { Text("价格需为非负金额，最多两位小数。").font(.caption).foregroundStyle(.red) }
        } header: { Text("地点与花费") }
        footer: { Text("仅点定位时申请使用期间的位置权限，不后台跟踪。地点可手填；价格按人民币分存入本餐，便于后续账本使用。定位和价格不发送给 AI。") }
    }

    private func loadExistingPhotos() async {
        guard !existingPhotosLoaded, let editing else { return }
        existingPhotosLoaded = true; loadingExistingPhotos = true
        let beforeFile = editing.imageFileName, afterFile = editing.afterImageFileName
        async let before = Self.loadPhoto(beforeFile)
        async let after = Self.loadPhoto(afterFile)
        let loaded = await (before, after)
        guard !Task.isCancelled else { existingPhotosLoaded = false; loadingExistingPhotos = false; return }
        if !imageChanged { image = loaded.0 }
        if !afterImageChanged { afterImage = loaded.1 }
        loadingExistingPhotos = false
        if (beforeFile != nil && loaded.0 == nil) || (afterFile != nil && loaded.1 == nil) {
            errorMessage = "部分原照片无法读取，请重新选择照片；未换图时保留原文件引用。"
        }
    }
    private static func loadPhoto(_ file: String?) async -> UIImage? {
        guard let file else { return nil }; return await ImageStore.loadAsync(file)
    }

    private func photoDidChange() {
        cancelEstimate()
        if !items.isEmpty { analysisNeedsUpdate = true }
    }

    private var noteSection: some View {
        Section("文字描述(可选,能显著提高估算精度)") {
            TextField("例如:少油、一碗米饭、半份鸡胸肉", text: Binding(get: { note }, set: { note = $0; photoDidChange() }), axis: .vertical)
                .lineLimit(2...4)
        }
    }

    private var estimateSection: some View {
        Section {
            Button {
                estimate()
            } label: {
                HStack {
                    if isLoading {
                        ProgressView()
                        Text("AI 估算中…")
                    } else {
                        Label(afterImage != nil ? "AI 对比实际摄入" : "AI 估算热量", systemImage: "sparkles")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(loadingExistingPhotos || processingPhoto || processingAfterPhoto || isLoading || (afterImage != nil && image == nil) || (image == nil && note.trimmingCharacters(in: .whitespaces).isEmpty))
            Button("查看餐前餐后 AI 提示词") { showPrompt = true }
            if analysisNeedsUpdate { Text("照片已变更，营养数值未更新；请重新估算或手动核对。").font(.caption).foregroundStyle(.orange) }
            if afterImage != nil && image == nil { Text("对比需要餐前照片，请先补充。").font(.caption).foregroundStyle(.red) }
        } footer: {
            Text("两张照片会一起发送给所选 AI，估算实际吃下的量。只有餐前照时默认整份食用。照片估算存在误差，保存前可逐项修改。")
        }
    }

    private var errorSection: some View {
        Section {
            Label(errorMessage ?? "", systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }

    private var resultSection: some View {
        Section("识别结果(点击可修改)") {
            ForEach($items) { $food in
                foodEditor(food: $food)
            }
            .onDelete { items.remove(atOffsets: $0) }
            if !advice.isEmpty {
                Label(advice, systemImage: "lightbulb")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var totalSection: some View {
        Section("合计") {
            HStack {
                Text("总热量").font(.subheadline)
                Spacer()
                Text("\(items.reduce(0) { $0 + $1.kcal }.kcalText) 千卡")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(Theme.intake)
            }
            HStack(spacing: 16) {
                Text("蛋白 \(items.reduce(0) { $0 + $1.protein }.smartText)g")
                Text("碳水 \(items.reduce(0) { $0 + $1.carbs }.smartText)g")
                Text("脂肪 \(items.reduce(0) { $0 + $1.fat }.smartText)g")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: 单项编辑

    private func foodEditor(food: Binding<FoodItem>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("食物名", text: food.name)
                .font(.subheadline.weight(.semibold))
            TextField("份量(如 一碗(约200g))", text: food.portion)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                numericField(label: "千卡", value: food.kcal, tint: Theme.intake)
                numericField(label: "蛋白g", value: food.protein, tint: Theme.protein)
                numericField(label: "碳水g", value: food.carbs, tint: Theme.carbs)
                numericField(label: "脂肪g", value: food.fat, tint: Theme.fat)
            }
        }
        .padding(.vertical, 2)
    }

    private func numericField(label: String, value: Binding<Double>, tint: Color) -> some View {
        HStack(spacing: 3) {
            TextField("0", value: value, format: .number.precision(.fractionLength(0...1)))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.center)
                .font(.caption.monospacedDigit())
                .frame(minWidth: 34)
            Text(label)
                .font(.caption2)
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: 逻辑

    private func loadEditing() {
        guard !loaded else { return }
        loaded = true
        guard let meal = editing else { return }
        mealType = meal.mealType
        mealDate = meal.date
        note = meal.note
        items = meal.items
        place = meal.diningPlace; latitude = meal.latitude; longitude = meal.longitude
        price = meal.priceCents.map(MealPrice.text) ?? ""
        advice = meal.analysisAdvice; usedPhotoComparison = meal.usedPhotoComparison
        showAfterPhoto = meal.afterImageFileName != nil
    }

    private func cancelEstimate() {
        estimateTask?.cancel()
        estimateTask = nil
        estimateRevision = UUID()
        isLoading = false
    }
    private func estimate() {
        cancelEstimate()
        isLoading = true
        errorMessage = nil
        let revision = estimateRevision
        let currentImage = image
        let currentAfterImage = afterImage
        let currentNote = note
        estimateTask = Task {
            defer { if revision == estimateRevision { isLoading = false } }
            do {
                let jpeg: Data?
                if let currentImage {
                    guard let data = await Self.encodePhoto(currentImage) else { throw AIError.requestFailed("餐前照片处理失败，请重新选择。") }
                    jpeg = data
                } else { jpeg = nil }
                let afterJPEG: Data?
                if let currentAfterImage {
                    guard let data = await Self.encodePhoto(currentAfterImage) else { throw AIError.requestFailed("餐后照片处理失败，请重新选择。") }
                    afterJPEG = data
                } else { afterJPEG = nil }
                try Task.checkCancellation()
                let result = try await AIService.shared.estimateMeal(imageJPEG: jpeg, text: currentNote, afterImageJPEG: afterJPEG)
                guard !Task.isCancelled, revision == estimateRevision else { return }
                items = result.items; advice = result.advice
                usedPhotoComparison = afterJPEG != nil; analysisNeedsUpdate = false
                if result.items.isEmpty { errorMessage = result.advice.isEmpty ? "未识别出摄入的食物，请补充说明；若完全没吃，可手动记录 0 摄入。" : result.advice }
            } catch {
                guard !Task.isCancelled, revision == estimateRevision else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private nonisolated static func encodePhoto(_ img: UIImage) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            ImageStore.downscale(img, maxDimension: 1024).jpegData(compressionQuality: 0.7)
        }.value
    }

    private func save() {
        guard !saving, !loadingExistingPhotos, !processingPhoto, !processingAfterPhoto, hasContent, validPrice else { return }
        cancelEstimate(); location.cancel(); saving = true
        let beforeChanged = imageChanged, afterChanged = afterImageChanged
        let before = image, after = afterImage
        Task { @MainActor in
            defer { saving = false }
            var newFiles: [String] = []
            let oldBefore = editing?.imageFileName, oldAfter = editing?.afterImageFileName
            do {
                var newBefore: String?, newAfter: String?
                if beforeChanged, let before { newBefore = try await ImageStore.saveAsync(before); newFiles.append(newBefore!) }
                if afterChanged, let after { newAfter = try await ImageStore.saveAsync(after); newFiles.append(newAfter!) }
                let record = editing ?? MealRecord()
                record.date = mealDate; record.mealType = mealType; record.note = note; record.items = items
                record.diningPlace = place.trimmingCharacters(in: .whitespacesAndNewlines)
                record.latitude = latitude; record.longitude = longitude
                record.priceCents = price.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : MealPrice.cents(from: price)
                record.analysisAdvice = analysisNeedsUpdate ? "照片变更后未重新识别，当前营养值需手动核对。" : advice
                record.usedPhotoComparison = !analysisNeedsUpdate && usedPhotoComparison
                if beforeChanged { record.imageFileName = newBefore }
                if afterChanged { record.afterImageFileName = newAfter }
                if editing == nil { context.insert(record) }
                do { try context.save() }
                catch { context.rollback(); throw error }
                dismiss()
                if beforeChanged, let oldBefore { ImageStore.deleteAsync(oldBefore) }
                if afterChanged, let oldAfter { ImageStore.deleteAsync(oldAfter) }
            } catch {
                for file in newFiles { ImageStore.deleteAsync(file) }
                errorMessage = "保存失败，原照片已保留：\(error.localizedDescription)"
            }
        }
    }

    private func deleteRecord() {
        guard let record = editing, !saving else { return }
        cancelEstimate(); location.cancel()
        let files = [record.imageFileName, record.afterImageFileName].compactMap { $0 }
        context.delete(record)
        do {
            try context.save(); dismiss()
            for file in files { ImageStore.deleteAsync(file) }
        } catch { context.rollback(); errorMessage = "删除失败：\(error.localizedDescription)" }
    }
}
