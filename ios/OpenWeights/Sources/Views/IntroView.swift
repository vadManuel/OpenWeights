import SwiftUI

/// What the assistant wrote for this workout (#20), shown in the moment between Start and
/// the first set: the words arrive one by one, a bar fills while you settle in, and
/// the workout begins on its own after 15 seconds, or on a tap.
struct IntroView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 34
    let intro: AppModel.Intro
    @State private var shown = 0
    @State private var filled = false
    @State private var leaving = false

    var words: [String] { intro.line.split(separator: " ").map(String.init) }

    /// Time to read it, take a breath and get set (owner: 15 seconds).
    let duration: Double = 15

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 40)
            Text(intro.title)
                .font(.subheadline.weight(.bold)).foregroundStyle(Palette.accentText)
                .opacity(shown > 0 ? 1 : 0)
                .accessibilityHidden(true)
            FlowLayout(spacing: 9) {
                ForEach(Array(words.enumerated()), id: \.offset) { k, word in
                    Text(word)
                        .font(.system(size: size, weight: .heavy))
                        .foregroundStyle(Palette.text)
                        .opacity(k < shown ? 1 : 0)
                        .offset(y: k < shown || reduceMotion ? 0 : 14)
                        .blur(radius: k < shown || reduceMotion ? 0 : 6)
                }
            }
            .padding(.top, 12)
            .accessibilityHidden(true)
            // The bar fills while the workout gets ready: the one picture here, in the accent.
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.raised)
                    Capsule().fill(Palette.accent).frame(width: filled ? geo.size.width : 0)
                }
            }
            .frame(height: 6)
            .padding(.top, 28)
            .accessibilityHidden(true)
            Spacer(minLength: 40)
            Text(voiceOver ? "Double-tap to begin" : "Tap to begin")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.secondary)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 24)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { RubberFloor().ignoresSafeArea() }
        .contentShape(Rectangle())
        .onTapGesture(perform: begin)
        .opacity(leaving ? 0 : 1)
        .scaleEffect(leaving && !reduceMotion ? 1.04 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(intro.title). \(intro.line)")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Begins the workout")
        .accessibilityAction { begin() }
        .task { await play() }
    }

    func play() async {
        let step = reduceMotion ? 0 : 0.07
        for k in 1...max(1, words.count) {
            withAnimation(reduceMotion ? .easeIn(duration: 0.3) : .spring(duration: 0.45, bounce: 0.2)) { shown = k }
            if step > 0 { try? await Task.sleep(for: .seconds(step)) }
        }
        if reduceMotion { shown = words.count }
        withAnimation(.linear(duration: duration)) { filled = true }
        // With VoiceOver on, it waits for the user: the line is read out first.
        guard !voiceOver else { return }
        try? await Task.sleep(for: .seconds(duration))
        guard !Task.isCancelled else { return }
        begin()
    }

    func begin() {
        guard !leaving else { return }
        withAnimation(.easeOut(duration: 0.35)) { leaving = true }
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            model.intro = nil
            // Start the guide from here too, not only from the guided screen noticing (belt and braces).
            if let w = model.activeWorkout, !model.showingList, !w.guideSteps.isEmpty, w.guide == nil { model.enterGuide() }
        }
    }
}
