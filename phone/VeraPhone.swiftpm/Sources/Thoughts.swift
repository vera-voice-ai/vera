import HermesBridge
import Observation
import SwiftUI
import UIKit

/// «Мысли» — Vera's blog about herself, for the owner first: a working set of ten thoughts (plugin vera-public, tool
/// `public_thought`). Read here one a screen, like a feed; each answered «интересно» (would read this), «мимо», «в пост»
/// (make the next diary post of it) and, if he wants, his words — spoken (the phone's own ears) or typed. Every answered
/// one is remade or dropped on the next run — at night or by «сформировать» (RPC `thoughts_make`), which also tops the set
/// up to ten. RPC `thoughts_list` / `thought_answer` in the core; nothing goes out from here.
@MainActor @Observable
final class Thoughts {
    struct Item: Identifiable, Equatable {
        let id: String, day: String, text: String, kind: String, about: String
        var choice: String, words: String
        /// A rewrite by his words: the thought it remakes and the words it answers. `dim` — «мимо» without words.
        var redoOf = "", comment = "", redoMark = "", dim = false
    }

    private(set) var items: [Item] = []
    private(set) var problem: String?
    private(set) var loading = false
    /// «сформировать» pressed: Vera is making them — the line shown, and the list re-read while it lasts.
    private(set) var making: String?
    @ObservationIgnored private var makingTask: Task<Void, Never>?
    @ObservationIgnored var core: ((String, [String: JSONValue]) async -> JSONValue?)?

    func refresh() async {
        guard let core, !loading else { return }
        loading = true; defer { loading = false }
        guard let r = await core("plugin.vera-public.thoughts_list", [:]), r["ok"]?.bool == true else {
            problem = items.isEmpty ? "ядро не ответило — нет связи" : nil
            return
        }
        problem = nil
        items = (r["items"]?.array ?? []).compactMap { o in
            guard let id = o["id"]?.string else { return nil }
            return Item(id: id, day: o["day"]?.string ?? "", text: o["text"]?.string ?? "", kind: o["kind"]?.string ?? "",
                        about: o["about"]?.string ?? "", choice: o["choice"]?.string ?? "", words: o["words"]?.string ?? "",
                        redoOf: o["redo_of"]?.string ?? "", comment: o["comment"]?.string ?? "",
                        redoMark: o["redo_mark"]?.string ?? "", dim: o["dim"]?.bool ?? false)
        }
    }

    /// His «сформировать»: the core runs Vera's «Мысли» now; the list is re-read every 30 s for ten minutes.
    func make() async {
        guard let core, makingTask == nil else { return }
        let r = await core("plugin.vera-public.thoughts_make", [:])
        guard r?["ok"]?.bool == true else {
            problem = r?["error"]?.string ?? "ядро не ответило — нет связи"
            return
        }
        problem = nil
        making = r?["text"]?.string ?? "Вера формирует — придут через несколько минут"
        makingTask = Task { [weak self] in
            for _ in 0..<20 {
                try? await Task.sleep(for: .seconds(30))
                guard let self, !Task.isCancelled else { return }
                await self.refresh()
            }
            self?.making = nil
            self?.makingTask = nil
        }
    }

    func answer(_ id: String, choice: String, text: String = "") async {
        guard let i = items.firstIndex(where: { $0.id == id }), let core else { return }
        let before = items[i]
        if !choice.isEmpty { items[i].choice = choice }
        if !text.isEmpty { items[i].words = items[i].words.isEmpty ? text : items[i].words + " · " + text }
        let r = await core("plugin.vera-public.thought_answer", ["id": .string(id), "choice": .string(choice), "text": .string(text)])
        if r?["ok"]?.bool != true { items[i] = before; problem = "ответ не дошёл до ядра — повтори" } else { problem = nil }
    }
}

struct ThoughtsScreen: View {
    let thoughts: Thoughts
    let talk: Conversation
    @State private var current: String?
    @State private var listening: String?
    @State private var startedMic = false
    @State private var typing: String?
    @State private var typed = ""

    var body: some View {
        ZStack {
            Palette.background.ignoresSafeArea()
            if thoughts.items.isEmpty {
                empty
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(thoughts.items) { item in
                            page(item).containerRelativeFrame([.horizontal, .vertical]).id(item.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
                .scrollIndicators(.hidden)
                .scrollPosition(id: $current)
            }
        }
        .overlay(alignment: .top) { makeBar }
        .task {
            await thoughts.refresh()
            if current == nil {
                current = thoughts.items.first(where: { $0.choice.isEmpty && $0.words.isEmpty })?.id ?? thoughts.items.first?.id
            }
        }
        .onChange(of: current) { _, _ in cancelListening() }
        .onDisappear { cancelListening() }
        .sheet(item: Binding(get: { typing.map { Typing(id: $0) } }, set: { typing = $0?.id })) { t in
            NavigationStack {
                Form { TextField("что думаешь об этой мысли", text: $typed, axis: .vertical).lineLimit(3...8) }
                    .navigationTitle("Своими словами").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Отмена") { typing = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Отправить") {
                                let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                                typing = nil; typed = ""
                                if !text.isEmpty { Task { await thoughts.answer(t.id, choice: "", text: text) } }
                            }
                        }
                    }
            }
            .presentationDetents([.medium])
        }
    }

    private struct Typing: Identifiable { let id: String }

    /// «сформировать» on top: Vera remakes what he answered and tops the set up to ten (in the core, in the background).
    private var makeBar: some View {
        HStack(spacing: 10) {
            if let m = thoughts.making {
                ProgressView().controlSize(.small).tint(Palette.vera)
                Text(m).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink.opacity(0.7)).lineLimit(2)
            } else {
                Text("\(thoughts.items.count) в наборе").font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Palette.ink.opacity(0.45))
            }
            Spacer(minLength: 0)
            Button { Task { await thoughts.make() } } label: {
                Label("сформировать", systemImage: "sparkles")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.vera)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Capsule().stroke(Palette.vera.opacity(0.6), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(thoughts.making != nil)
            .opacity(thoughts.making != nil ? 0.4 : 1)
        }
        .padding(.horizontal, 22).padding(.top, 8)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles").font(.system(size: 40)).foregroundStyle(Palette.vera)
            Text(thoughts.loading ? "смотрю, что есть…" : thoughts.problem ?? "Мыслей пока нет")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink.opacity(0.85))
            Text("Ночью Вера разбирает твои ответы и добирает набор до десяти мыслей о себе. «сформировать» — сейчас.")
                .font(.system(size: 13)).foregroundStyle(Palette.ink.opacity(0.5)).multilineTextAlignment(.center)
            Button("обновить") { Task { await thoughts.refresh() } }
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(Palette.vera).padding(.top, 6)
        }
        .padding(32)
    }

    private static let kindIcon = ["сделала": "checkmark.seal", "заметила": "eye", "идея": "lightbulb", "вопрос": "questionmark.bubble"]

    private func page(_ item: Thoughts.Item) -> some View {
        HStack(alignment: .bottom, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                Spacer(minLength: 0)
                Label(item.kind.isEmpty ? "мысль" : item.kind, systemImage: Self.kindIcon[item.kind] ?? "sparkles")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.vera)
                if !item.redoOf.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(item.redoMark.isEmpty ? "переделка" : "переделка · ты: \(item.redoMark)",
                              systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.ink.opacity(0.55))
                        if !item.comment.isEmpty {
                            Text("ты: «\(item.comment)»").font(.system(size: 13)).foregroundStyle(Palette.ink.opacity(0.7)).lineLimit(3)
                        }
                    }
                }
                Text(item.text).font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.ink.opacity(item.dim ? 0.4 : 1)).fixedSize(horizontal: false, vertical: true)
                Text([item.day, item.about].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.ink.opacity(0.45))
                if listening == item.id {
                    Label("говори — услышу одну фразу", systemImage: "waveform")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.vera)
                } else if !item.words.isEmpty {
                    Text("ты: «\(item.words)»").font(.system(size: 13)).foregroundStyle(Palette.ink.opacity(0.7)).lineLimit(3)
                }
                if let p = thoughts.problem { Text(p).font(.system(size: 12)).foregroundStyle(.orange) }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 16) {
                action("heart.fill", "интересно", on: item.choice == "like") { Task { await thoughts.answer(item.id, choice: "like") } }
                action("xmark", "мимо", on: item.choice == "dislike") { Task { await thoughts.answer(item.id, choice: "dislike") } }
                action("megaphone.fill", "в пост", on: item.choice == "post") { Task { await thoughts.answer(item.id, choice: "post") } }
                action("mic.fill", "голосом", on: listening == item.id) { listen(item.id) }
                action("square.and.pencil", "текстом", on: false) { typed = ""; typing = item.id }
            }
            .padding(.bottom, 28)
        }
        .padding(.horizontal, 22)
    }

    private func action(_ icon: String, _ label: String, on: Bool, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(on ? .white : Palette.ink.opacity(0.8))
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(on ? Palette.vera : Palette.ink.opacity(0.07)))
                Text(label).font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.ink.opacity(0.65))
            }
        }
        .buttonStyle(.plain)
    }

    /// His words in his voice: the phone's ears take the next phrase (the microphone opened for it if it was off).
    private func listen(_ id: String) {
        if listening == id { cancelListening(); return }
        listening = id
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task {
            if !talk.on { startedMic = true; await talk.start() }
            talk.capture = { text in
                Task { @MainActor in
                    listening = nil
                    if startedMic { startedMic = false; talk.stop() }
                    await thoughts.answer(id, choice: "", text: text)
                }
            }
        }
    }

    private func cancelListening() {
        guard listening != nil else { return }
        talk.capture = nil
        listening = nil
        if startedMic { startedMic = false; talk.stop() }
    }
}
