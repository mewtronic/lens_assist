import AVFoundation
import BuddyCore
import Charts
import PhotosUI
import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppModel
    var body: some View {
        TabView(selection: $app.tab) {
            TalkView().tabItem { Label("Buddy", systemImage: "waveform") }.tag(0)
            FoodView().tabItem { Label("Food", systemImage: "fork.knife") }.tag(1)
            MeetingView().tabItem { Label("Meeting", systemImage: "person.3") }.tag(2)
            DashboardView().tabItem { Label("Log", systemImage: "chart.bar.doc.horizontal") }.tag(3)
        }
        .tint(Brand.navy)
    }
}

// MARK: - status pill

struct StatusBar: View {
    @EnvironmentObject var net: NetworkMonitor
    @EnvironmentObject var brain: Brain
    @EnvironmentObject var ears: Ears
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(net.isOnline ? "Online" : "Offline", systemImage: net.isOnline ? "wifi" : "wifi.slash")
                    .font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(net.isOnline ? Color.green.opacity(0.2) : Color.orange.opacity(0.25), in: Capsule())
                Toggle("Simulate offline", isOn: $net.simulateOffline).font(.caption).toggleStyle(.switch).fixedSize()
            }
            Text("\(brain.status) · \(ears.status)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

// MARK: - Buddy (voice assistant)

enum Brand {
    /// Lenskart navy (from the logo) and a soft teal accent.
    static let navy = Color(red: 1 / 255, green: 0, blue: 69 / 255)
    static let teal = Color(red: 0, green: 0.72, blue: 0.78)
}

/// Lenskart's logo if it is bundled (it is not committed to the public repo), otherwise a glasses mark.
struct LenskartMark: View {
    var height: CGFloat = 22
    var body: some View {
        if UIImage(named: "LenskartLogo") != nil {
            Image("LenskartLogo").resizable().scaledToFit().frame(height: height)
        } else {
            Image(systemName: "eyeglasses").font(.system(size: height)).foregroundStyle(Brand.navy)
        }
    }
}

/// The assistant's face: breathes while thinking, follows your voice while listening.
struct BuddyOrb: View {
    var level: Float
    var listening: Bool
    var thinking: Bool
    var speaking: Bool
    var size: CGFloat = 120
    @State private var pulse = false
    var body: some View {
        ZStack {
            Circle().fill(Brand.teal.opacity(0.18))
                .scaleEffect(listening ? 1 + CGFloat(level) * 0.45 : (pulse && (thinking || speaking) ? 1.18 : 1.0))
            Circle().fill(LinearGradient(colors: [Brand.teal, Brand.navy], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: size * 0.72, height: size * 0.72)
                .shadow(color: Brand.teal.opacity(0.5), radius: listening ? 18 : 8)
            Image(systemName: listening ? "waveform" : (speaking ? "speaker.wave.2.fill" : (thinking ? "ellipsis" : "eyeglasses")))
                .font(.system(size: size * 0.26, weight: .semibold)).foregroundStyle(.white)
                .symbolEffect(.variableColor.iterative, isActive: listening || speaking)
        }
        .frame(width: size, height: size)
        .animation(.easeInOut(duration: 0.12), value: level)
        .onAppear { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true } }
    }
}

struct TalkView: View {
    @EnvironmentObject var a: Assistant
    @EnvironmentObject var ears: Ears
    @EnvironmentObject var voice: Voice
    @State private var typed = ""
    @State private var showCamera = false
    @State private var photo: UIImage?

    private let suggestions = [
        "What's the weather in Bengaluru today?",
        "Mera naam Aditya hai aur mujhe blue frames pasand hain",
        "Which frame shape suits a round face?",
        "Kal ki meeting ke liye yaad dilana",
    ]

    private var stateText: String {
        if ears.listening { return ears.partial.isEmpty ? "Listening… speak in English or Hindi" : ears.partial }
        if a.busy { return "Thinking…" }
        if voice.speaking { return "Speaking… tap the mic to interrupt" }
        return "Tap the mic and talk to me"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                StatusBar().padding(.horizontal)
                if a.lines.isEmpty {
                    Spacer()
                    BuddyOrb(level: ears.level, listening: ears.listening, thinking: a.busy, speaking: voice.speaking, size: 150)
                    Text("Hi, I'm Buddy").font(.title2.bold()).foregroundStyle(Brand.navy)
                    Text("Your Lenskart assistant. I understand English, हिंदी and Hinglish, and I work offline too.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 30)
                    VStack(spacing: 8) {
                        ForEach(suggestions, id: \.self) { s in
                            Button { voice.stop(); Task { await a.handle(s) } } label: {
                                Text(s).font(.footnote).padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(Brand.teal.opacity(0.12), in: Capsule())
                            }.buttonStyle(.plain).foregroundStyle(Brand.navy)
                        }
                    }.padding(.top, 6)
                    Spacer()
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 10) {
                                ForEach(a.lines) { line in Bubble(line: line).id(line.id) }
                            }.padding()
                        }
                        .onChange(of: a.lines.count) { _, _ in withAnimation { proxy.scrollTo(a.lines.last?.id) } }
                    }
                }
                if let e = a.lastError { Text(e).font(.caption).foregroundStyle(.red).padding(.horizontal) }
                if a.pendingAction != nil {
                    HStack(spacing: 12) {
                        Button { Task { await a.handle("yes") } } label: { Label("Yes, go", systemImage: "checkmark") }
                            .buttonStyle(.borderedProminent).tint(Brand.navy)
                        Button { Task { await a.handle("no") } } label: { Label("Cancel", systemImage: "xmark") }
                            .buttonStyle(.bordered)
                    }.padding(.horizontal)
                }
                if let p = photo {
                    HStack {
                        Image(uiImage: p).resizable().scaledToFill().frame(width: 56, height: 56).clipped().cornerRadius(8)
                        Text("Photo attached. Ask about it, e.g. \"What's written here?\"").font(.caption)
                        Spacer()
                        Button { photo = nil } label: { Image(systemName: "xmark.circle.fill") }
                    }.padding(.horizontal)
                }
                HStack(spacing: 10) {
                    if !a.lines.isEmpty {
                        BuddyOrb(level: ears.level, listening: ears.listening, thinking: a.busy, speaking: voice.speaking, size: 38)
                    }
                    Text(stateText).font(.footnote).foregroundStyle(ears.listening ? Brand.navy : .secondary).lineLimit(2)
                    Spacer()
                }.padding(.horizontal)
                HStack(spacing: 10) {
                    Button { showCamera = true } label: { Image(systemName: "camera.fill").font(.title2).foregroundStyle(Brand.navy) }
                    TextField("Type, or tap the mic", text: $typed).textFieldStyle(.roundedBorder).onSubmit(send)
                    Button(action: micTapped) {
                        ZStack {
                            Circle().fill(ears.listening ? Color.red : Brand.navy).frame(width: 54, height: 54)
                                .scaleEffect(1 + CGFloat(ears.level) * 0.25)
                            Image(systemName: ears.listening ? "stop.fill" : "mic.fill").font(.title2).foregroundStyle(.white)
                        }
                    }.disabled(a.busy && !ears.listening)
                }.padding(.horizontal).padding(.bottom, 8)
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) { LenskartMark(height: 20); Text("Buddy").font(.headline).foregroundStyle(Brand.navy) }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("New chat") { a.resetConversation() } }
            }
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showCamera) { CameraPicker { photo = $0 }.ignoresSafeArea() }
        }
    }

    private func micTapped() {
        if ears.listening { ears.finish(); return }
        if voice.speaking { voice.stop() }  // barge-in: tapping the mic cuts Buddy off
        let img = photo
        Task {
            if let img {
                do {
                    let heard = try await ears.listenOnce()
                    if !heard.text.isEmpty { photo = nil; await a.handle(heard.text, asrMs: heard.asrMs, image: img) }
                } catch { a.lastError = error.localizedDescription }
            } else { await a.talk() }
        }
    }

    private func send() {
        let t = typed.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        typed = ""
        let img = photo; photo = nil
        voice.stop()
        Task { await a.handle(t, image: img) }
    }
}

struct Bubble: View {
    let line: ChatLine
    var body: some View {
        VStack(alignment: line.role == "user" ? .trailing : .leading, spacing: 3) {
            Text(line.text).padding(10)
                .foregroundStyle(line.role == "user" ? Color.white : Color.primary)
                .background(line.role == "user" ? Brand.navy : Brand.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
            if let r = line.route {
                HStack(spacing: 4) {
                    Image(systemName: r.hasPrefix("CLOUD") ? "cloud" : "iphone")
                    Text("\(r)\(line.ms.map { " · \($0) ms" } ?? "")")
                    if let why = line.reason { Text("· \(why)").lineLimit(1) }
                }.font(.caption2).foregroundStyle(r.hasPrefix("CLOUD") ? .blue : .green)
            }
        }.frame(maxWidth: .infinity, alignment: line.role == "user" ? .trailing : .leading)
    }
}

// MARK: - Food

struct FoodView: View {
    @EnvironmentObject var log: FoodLog
    @EnvironmentObject var ears: Ears
    @EnvironmentObject var seer: Seer
    @EnvironmentObject var net: NetworkMonitor
    @State private var showCamera = false
    @State private var picks: [PhotosPickerItem] = []
    @State private var editing: (meal: UUID, item: FoodItem)?
    @State private var voiceNote = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Button { showCamera = true } label: { Label("Snap meal", systemImage: "camera.fill") }.buttonStyle(.borderedProminent)
                        PhotosPicker(selection: $picks, maxSelectionCount: 12, matching: .images) {
                            Label("Photos", systemImage: "photo.on.rectangle")
                        }.buttonStyle(.bordered)
                        if log.analysing > 0 { ProgressView().padding(.leading, 6); Text("\(log.analysing)").font(.caption) }
                    }
                    Toggle("Use cloud model when online (more accurate)", isOn: $log.useCloudWhenOnline).font(.caption)
                    Text(log.useCloudWhenOnline && net.isOnline ? "Cloud: Claude Sonnet 5.5 + INDB" : "On this phone: \(seer.choice.rawValue) + INDB · \(seer.status)")
                        .font(.caption2).foregroundStyle(.secondary)
                    if let e = log.lastError { Text(e).font(.caption).foregroundStyle(.red) }
                    if !log.unitGrams.isEmpty {
                        Text("Learned: " + log.unitGrams.map { "your \($0.key) ≈ \(Int($0.value)) g" }.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Today") { DayTotals(n: log.totals(on: Date()), targets: log.targets, meals: log.meals(on: Date())) }
                Section("Insights") { ForEach(log.insights(), id: \.self) { Text($0).font(.callout) } }
                Section("This week") { WeekChart(days: log.lastDays(7), target: log.targets.protein) }
                Section("Meals") {
                    ForEach(log.meals) { meal in
                        MealCard(meal: meal, photo: log.photo(meal), onItem: { editing = (meal.id, $0) },
                                 onAnswer: { log.answer(meal: meal.id, option: $0) },
                                 onVoice: { fixByVoice(meal.id) })
                    }.onDelete { idx in idx.map { log.meals[$0] }.forEach(log.delete) }
                    if !voiceNote.isEmpty { Text(voiceNote).font(.caption) }
                }
            }
            .navigationTitle("Food log")
            .onAppear { if log.cameraRequested { log.cameraRequested = false; showCamera = true } }
            .onChange(of: log.cameraRequested) { _, v in if v { log.cameraRequested = false; showCamera = true } }
            .sheet(isPresented: $showCamera) {
                CameraPicker { img in if let img { Task { await analyse(img) } } }.ignoresSafeArea()
            }
            .sheet(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
                if let e = editing { ItemEditor(mealId: e.meal, item: e.item).environmentObject(log) }
            }
            .onChange(of: picks) { _, items in
                let chosen = items; picks = []
                Task {
                    if log.useCloudWhenOnline && net.isOnline {
                        await withTaskGroup(of: Void.self) { g in
                            for it in chosen {
                                g.addTask { @MainActor in
                                    if let d = try? await it.loadTransferable(type: Data.self), let img = UIImage(data: d) { await log.analyse(img) }
                                }
                            }
                        }
                    } else {
                        // One at a time on the phone: the GPU runs one model pass at a time anyway.
                        for it in chosen {
                            if let d = try? await it.loadTransferable(type: Data.self), let img = UIImage(data: d) { await analyse(img) }
                        }
                    }
                }
            }
        }
    }

    private func analyse(_ img: UIImage) async {
        if log.useCloudWhenOnline && net.isOnline { await log.analyse(img) } else { await log.analyseOnPhone(img, seer: seer) }
    }

    private func fixByVoice(_ meal: UUID) {
        Task {
            voiceNote = "Listening… say e.g. \"dal half katori\" or \"rice 200 grams\""
            if let heard = try? await ears.listenOnce(), !heard.text.isEmpty {
                voiceNote = "\"\(heard.text)\" → " + log.applyVoiceCorrection(heard.text, meal: meal)
            } else { voiceNote = "Didn't catch that." }
        }
    }
}

func fmt(_ v: Double?, _ unit: String) -> String {
    guard let v else { return "–" }
    return v >= 100 ? "\(Int(v.rounded())) \(unit)" : String(format: "%.1f %@", v, unit)
}

struct DayTotals: View {
    let n: Nutrients; let targets: Targets; let meals: [Meal]
    var body: some View {
        let lo = meals.reduce(0) { $0 + $1.kcalRange.0 }, hi = meals.reduce(0) { $0 + $1.kcalRange.1 }
        VStack(alignment: .leading, spacing: 6) {
            Text(hi - lo > (n.kcal ?? 0) * 0.1 ? "\(Int(lo))–\(Int(hi)) kcal" : "\(Int(n.kcal ?? 0)) kcal").font(.title2.bold())
            Text("of about \(Int(targets.kcal)) kcal · \(meals.count) meal(s)").font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                GridRow { Text("Protein \(fmt(n.protein_g, "g"))"); Text("Carbs \(fmt(n.carb_g, "g"))"); Text("Fat \(fmt(n.fat_g, "g"))") }
                GridRow { Text("Fibre \(fmt(n.fibre_g, "g"))"); Text("Iron \(fmt(n.iron_mg, "mg"))"); Text("Calcium \(fmt(n.calcium_mg, "mg"))") }
                GridRow { Text("Sodium \(fmt(n.sodium_mg, "mg"))"); Text("Vit C \(fmt(n.vit_c_mg, "mg"))"); Text("Sugar \(fmt(n.free_sugar_g, "g"))") }
            }.font(.caption)
        }
    }
}

struct WeekChart: View {
    let days: [(Date, Nutrients)]; let target: Double
    var body: some View {
        Chart {
            ForEach(days, id: \.0) { d in
                BarMark(x: .value("Day", d.0, unit: .day), y: .value("kcal", d.1.kcal ?? 0)).foregroundStyle(.orange.opacity(0.7))
                LineMark(x: .value("Day", d.0, unit: .day), y: .value("Protein ×10", (d.1.protein_g ?? 0) * 10)).foregroundStyle(.blue)
            }
            RuleMark(y: .value("Protein target ×10", target * 10)).foregroundStyle(.blue.opacity(0.4)).lineStyle(StrokeStyle(dash: [4]))
        }
        .frame(height: 150)
        Text("Bars: calories. Line: protein ×10 (dashed: \(Int(target)) g reference).").font(.caption2).foregroundStyle(.secondary)
    }
}

struct MealCard: View {
    let meal: Meal; let photo: UIImage?
    var onItem: (FoodItem) -> Void
    var onAnswer: (FoodQuestion.Option) -> Void
    var onVoice: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                if let photo { Image(uiImage: photo).resizable().scaledToFill().frame(width: 64, height: 64).clipped().cornerRadius(8) }
                VStack(alignment: .leading) {
                    let r = meal.kcalRange, k = meal.totals.kcal ?? 0
                    Text(r.1 - r.0 > k * 0.12 ? "\(Int(r.0))–\(Int(r.1)) kcal" : "\(Int(k)) kcal").font(.headline)
                    Text("\(meal.slot) · \(meal.date.formatted(date: .omitted, time: .shortened)) · \(String(format: "%.1f", Double(meal.latencyMs) / 1000)) s · ₹\(String(format: "%.2f", meal.costINR))")
                        .font(.caption2).foregroundStyle(.secondary)
                    Text("P \(fmt(meal.totals.protein_g, "g")) · C \(fmt(meal.totals.carb_g, "g")) · F \(fmt(meal.totals.fat_g, "g")) · Fe \(fmt(meal.totals.iron_mg, "mg")) · Na \(fmt(meal.totals.sodium_mg, "mg"))")
                        .font(.caption2)
                }
                Spacer()
                Button(action: onVoice) { Image(systemName: "mic") }.buttonStyle(.borderless)
            }
            ForEach(meal.items) { it in
                Button { onItem(it) } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(it.name + (it.corrected ? " ✓" : "")).font(.subheadline)
                            Text("\(it.source == "INDB" ? "INDB: \(it.tableName)" : "estimate") · \(it.how)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(it.gramsHigh - it.gramsLow > it.grams * 0.15 ? "\(Int(it.gramsLow))–\(Int(it.gramsHigh)) g" : "\(Int(it.grams)) g").font(.caption.monospacedDigit())
                        Text("\(Int(it.nutrients.kcal ?? 0)) kcal").font(.caption.monospacedDigit()).frame(width: 64, alignment: .trailing)
                    }
                }.buttonStyle(.plain)
            }
            if let q = meal.question, meal.answer == nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text(q.text).font(.subheadline.bold())
                    HStack { ForEach(q.options, id: \.label) { o in Button(o.label) { onAnswer(o) }.buttonStyle(.bordered).font(.caption) } }
                }.padding(8).background(Color.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            } else if let a = meal.answer { Text("You said: \(a)").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct ItemEditor: View {
    @EnvironmentObject var log: FoodLog
    @Environment(\.dismiss) var dismiss
    let mealId: UUID; let item: FoodItem
    @State private var grams: Double = 0
    @State private var query = ""
    var body: some View {
        NavigationStack {
            Form {
                Section("Portion") {
                    Text("\(Int(grams)) g").font(.title.bold())
                    HStack { ForEach([0.5, 0.75, 1.25, 1.5, 2.0], id: \.self) { f in Button("×\(f.formatted())") { grams = (item.grams * f / 5).rounded() * 5 }.buttonStyle(.bordered) } }
                    Slider(value: $grams, in: 5...max(800, item.grams * 3), step: 5)
                    Button("Save portion") { log.setGrams(meal: mealId, item: item.id, grams: grams); dismiss() }.buttonStyle(.borderedProminent)
                }
                Section("Wrong dish? Pick from INDB") {
                    TextField("Search dishes", text: $query)
                    ForEach(FoodTable.search(query)) { d in
                        Button { log.replace(meal: mealId, item: item.id, with: d); dismiss() } label: {
                            HStack { Text(d.dish); Spacer(); Text("\(Int(d.per100.kcal ?? 0)) kcal/100g").font(.caption) }
                        }
                    }
                }
            }
            .navigationTitle(item.name)
            .onAppear { grams = item.grams; query = item.name.split(separator: " ").first.map(String.init) ?? "" }
        }
    }
}

// MARK: - Meeting

/// Live preview of the meeting camera.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.preview.session = session
        v.preview.videoGravity = .resizeAspectFill
        return v
    }
    func updateUIView(_ uiView: PreviewView, context: Context) {}
}

struct MeetingView: View {
    @EnvironmentObject var rec: MeetingRecorder
    @EnvironmentObject var net: NetworkMonitor
    @State private var tab = 0
    @State private var renaming: Int?
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(net.pathOnline ? "Network on" : "No network: fully offline", systemImage: net.pathOnline ? "antenna.radiowaves.left.and.right" : "airplane")
                        .font(.caption.bold()).foregroundStyle(net.pathOnline ? .orange : .green)
                    Spacer()
                    if rec.recording { Text(String(format: "%02d:%02d", Int(rec.elapsed) / 60, Int(rec.elapsed) % 60)).monospacedDigit() }
                }
                if !rec.recording {
                    Toggle("Record video too (saved apart from the audio)", isOn: $rec.recordVideo).font(.caption)
                }
                if rec.recording, let cam = rec.camera {
                    CameraPreview(session: cam.session).frame(height: 150).clipShape(RoundedRectangle(cornerRadius: 12))
                }
                Button {
                    Task { if rec.recording { await rec.stop() } else { await rec.start() } }
                } label: {
                    Label(rec.recording ? "Stop and write notes" : "Start meeting", systemImage: rec.recording ? "stop.fill" : "record.circle")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).tint(rec.recording ? .red : .accentColor)
                if !rec.stage.isEmpty { Text(rec.stage).font(.caption).foregroundStyle(.secondary) }
                if let e = rec.lastError { Text(e).font(.caption).foregroundStyle(.red) }

                if rec.recording || rec.current == nil {
                    ScrollView {
                        (Text(rec.liveConfirmed) + Text(" " + rec.liveDraft).foregroundColor(.secondary))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if let m = rec.current {
                    Picker("", selection: $tab) { Text("Notes").tag(0); Text("Actions").tag(1); Text("Transcript").tag(2) }.pickerStyle(.segmented)
                    ScrollView { notesBody(m).frame(maxWidth: .infinity, alignment: .leading) }
                    HStack(spacing: 14) {
                        if let v = m.videoFile, FileManager.default.fileExists(atPath: rec.fileURL(v).path) {
                            ShareLink(item: rec.fileURL(v)) { Label("Video", systemImage: "video") }.font(.caption)
                        }
                        if let w = m.audioFile, FileManager.default.fileExists(atPath: rec.fileURL(w).path) {
                            ShareLink(item: rec.fileURL(w)) { Label("Audio", systemImage: "waveform") }.font(.caption)
                        }
                    }
                    HStack {
                        ShareLink(item: rec.markdown(m)) { Label("Share", systemImage: "square.and.arrow.up") }
                        Spacer()
                        Button("Rewrite notes") { Task { await rec.regenerateNotes() } }.font(.caption)
                    }
                }
            }
            .padding()
            .navigationTitle("Meeting notes")
            .alert("Name this speaker", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $newName)
                Button("Save") { if let s = renaming { rec.rename(s, to: newName) }; newName = "" }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    @ViewBuilder func notesBody(_ m: Meeting) -> some View {
        let n = m.notes ?? MeetingNotes()
        switch tab {
        case 0:
            VStack(alignment: .leading, spacing: 12) {
                section("Summary", n.summary)
                section("Decisions", n.decisions)
                section("Raised and dropped", n.dropped)
                Text("Notes written on this phone in \(Int(n.secondsToNotes)) s by \(n.model). Nothing left the phone.").font(.caption2).foregroundStyle(.secondary)
            }
        case 1:
            VStack(alignment: .leading, spacing: 10) {
                if n.actions.isEmpty { Text("No action items.") }
                ForEach(n.actions) { a in
                    VStack(alignment: .leading) {
                        Text(a.task).font(.body)
                        HStack {
                            Label(a.owner, systemImage: "person").foregroundStyle(a.owner == "Open" ? .orange : .primary)
                            Label(a.due, systemImage: "calendar").foregroundStyle(a.due == "No date" ? .secondary : .primary)
                        }.font(.caption)
                    }
                    Divider()
                }
            }
        default:
            VStack(alignment: .leading, spacing: 8) {
                Text("Tap a name to rename the speaker.").font(.caption2).foregroundStyle(.secondary)
                ForEach(m.lines) { l in
                    VStack(alignment: .leading, spacing: 2) {
                        Button(m.name(l.speaker)) { renaming = l.speaker; newName = m.name(l.speaker) }
                            .font(.caption.bold()).foregroundStyle(color(l.speaker))
                        Text(l.text)
                    }
                }
            }
        }
    }

    func section(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            if items.isEmpty { Text("None").foregroundStyle(.secondary) }
            ForEach(items, id: \.self) { Text("• " + $0) }
        }
    }

    func color(_ s: Int) -> Color { [.blue, .purple, .teal, .pink, .orange, .green][abs(s) % 6] }
}

// MARK: - Log, metrics, memory, settings

struct DashboardView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var a: Assistant
    @AppStorage("tunedChat") private var tunedChat = true
    @EnvironmentObject var brain: Brain
    @EnvironmentObject var ears: Ears
    @EnvironmentObject var voice: Voice
    @EnvironmentObject var food: FoodLog
    @EnvironmentObject var seer: Seer

    var body: some View {
        NavigationStack {
            List {
                Section("Cloud calls (Buddy chat)") {
                    let l = a.ledger
                    Text(String(format: "Total ₹%.4f of ₹%.2f budget · %d cloud / %d on-phone turns (%.0f%% on phone)",
                                l.totalINR, l.budgetINR, l.cloudTurns, l.localTurns, l.localShare * 100)).font(.callout.bold())
                    if let p50 = l.percentile(0.5), let p90 = l.percentile(0.9) {
                        Text("Time to first spoken word: p50 \(p50) ms · p90 \(p90) ms").font(.caption)
                    }
                    ForEach(l.calls.reversed()) { c in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(c.route) · \(c.model.replacingOccurrences(of: "us.anthropic.", with: "")) · ₹\(String(format: "%.4f", c.costINR)) · \(c.latencyMs) ms\(c.blocked ? " · BLOCKED" : "")").font(.caption.bold())
                            Text("tokens \(c.inputTokens) in / \(c.outputTokens) out · tools \(c.tools.joined(separator: ", "))").font(.caption2)
                            Text("Sent: \(c.payload)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    ShareLink(item: l.json()) { Label("Export log (JSON)", systemImage: "square.and.arrow.up") }
                }
                Section("Food analysis") {
                    Text(String(format: "%d meals · ₹%.2f · avg %.1f s per photo", food.meals.count,
                                food.meals.reduce(0) { $0 + $1.costINR },
                                food.meals.isEmpty ? 0 : Double(food.meals.reduce(0) { $0 + $1.latencyMs }) / Double(food.meals.count) / 1000)).font(.caption)
                }
                Section("Turns") {
                    ForEach(a.ledger.turns.suffix(20).reversed()) { t in
                        Text("\(t.route) [\(t.lang)] \(t.reason)\(t.asrMs.map { " · ASR \($0) ms" } ?? "")\(t.firstAudioMs.map { " · first word \($0) ms" } ?? "")\(t.tokensPerSecond.map { String(format: " · %.0f tok/s", $0) } ?? "")").font(.caption2)
                    }
                }
                Section("What Buddy remembers (on this phone only)") {
                    ForEach(a.memory.items) { m in
                        Text(m.kind == .secret ? "🔒 \(m.secret?.label ?? "secret") (kept on phone, never sent)" : m.text).font(.caption)
                    }.onDelete { idx in idx.map { a.memory.items[$0].id }.forEach(a.memory.delete); a.objectWillChange.send() }
                    Button("Forget everything", role: .destructive) { a.memory.clear(); a.objectWillChange.send() }
                }
                Section("On-phone models") {
                    Picker("Language model", selection: $brain.choice) { ForEach(LocalModelChoice.allCases) { Text($0.rawValue).tag($0) } }
                    Picker("Vision model", selection: $seer.choice) { ForEach(VisionModelChoice.allCases) { Text($0.rawValue).tag($0) } }
                    Text(seer.status).font(.caption)
                    Picker("Speech engine", selection: $ears.engine) { ForEach(SpeechEngine.allCases) { Text($0.rawValue).tag($0) } }
                    Picker("Speech language", selection: $ears.locale) { ForEach(Ears.locales, id: \.id) { Text($0.name).tag($0.id) } }
                    if ears.engine == .whisper {
                        Picker("Whisper model", selection: $ears.modelName) { ForEach(Ears.models, id: \.self) { Text($0.replacingOccurrences(of: "openai_whisper-", with: "")).tag($0) } }
                    }
                    Text(brain.status).font(.caption)
                    Text(ears.status).font(.caption)
                    if let t = brain.lastTokensPerSecond { Text(String(format: "Last generation: %.0f tok/s, first token %d ms", t, brain.lastFirstTokenMs ?? 0)).font(.caption) }
                    Picker("Hindi voice", selection: $voice.hiVoiceID) {
                        Text("Automatic").tag("")
                        ForEach(Voice.choices(for: .hi), id: \.identifier) { v in Text(Voice.label(v)).tag(v.identifier) }
                    }
                    Picker("English and Hinglish voice", selection: $voice.enVoiceID) {
                        Text("Automatic").tag("")
                        ForEach(Voice.choices(for: .en), id: \.identifier) { v in Text(Voice.label(v)).tag(v.identifier) }
                    }
                    Button("Hear the voices") {
                        voice.stop(); voice.speak("नमस्ते, मैं बडी हूँ।", lang: .hi); voice.speak("Hi, I'm Buddy. Kaise ho?", lang: .hinglish)
                    }
                    Text("Voices: " + voice.voiceNames.map { "\($0.key): \($0.value)" }.sorted().joined(separator: ", ")).font(.caption2)
                    Text("Siri's voices (Voice 1, Voice 2…) are listed only if iOS offers them to apps. Better voices: Settings › Accessibility › Spoken Content › Voices › Hindi or English (India) › download an Enhanced or Premium voice.").font(.caption2)
                    Button("Prepare for airplane mode") { Task { await app.prepareOffline() } }
                    if !app.prepStatus.isEmpty { Text(app.prepStatus).font(.caption) }
                }
                Section("Settings") {
                    Toggle("Reply in English only (off: reply in the user's language)", isOn: $a.englishOnly)
                    Toggle("Hindi/English tuned chat (QLoRA adapter, applies on next app start)", isOn: $tunedChat)
                    Text("Memory Buddy can still use on this iPhone: \(MemoryGuard.gb(MemoryGuard.availableGB))").font(.caption)
                    Toggle("Allow paid web search (Nova, ₹2.8 per search)", isOn: $a.allowPaidSearch)
                    Stepper(String(format: "Chat budget ₹%.2f", a.ledger.budgetINR), value: $a.ledger.budgetINR, in: 0.25...10, step: 0.25)
                }
                Section("Evaluations (measured with swift run buddy-eval)") { EvalSummary() }
            }
            .navigationTitle("Log")
        }
    }
}

struct EvalSummary: View {
    var body: some View {
        if let url = Bundle.main.url(forResource: "results", withExtension: "json"),
           let d = try? Data(contentsOf: url),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: [String: Any]] {
            ForEach(j.keys.sorted(), id: \.self) { k in
                Text("\(k): \(j[k]?["passed"] as? Int ?? 0)/\(j[k]?["cases"] as? Int ?? 0)").font(.caption)
            }
        } else { Text("Not bundled.").font(.caption) }
    }
}
