import BitChordCore
import SwiftUI

// The listening quiz: offered once after sign-in (and again from the foot of Settings), five
// questions that set the sound up for how this person listens. Skippable at any point; answered
// or skipped, it is marked done on the account, so another device signed in to it doesn't ask.

/// One answer: what it reads as, and what it sets.
private struct QuizOption: Identifiable {
    let id: String
    let symbol: String
    let title: String
    let detail: String
    let apply: @MainActor (AppSettings) -> Void
}

private struct QuizQuestion: Identifiable {
    let id: String
    let title: String
    let options: [QuizOption]
}

struct ListeningQuiz: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// 0 is the introduction, 1...questions.count the questions, then the closing page.
    @State private var step = 0
    @State private var chosen: [String: String] = [:]

    private var questions: [QuizQuestion] { Self.allQuestions }
    private var finished: Bool { step > questions.count }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if step == 0 {
                        intro
                    } else if finished {
                        closing
                    } else {
                        question(questions[step - 1])
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 24)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
                .animation(.snappy(duration: 0.3), value: step)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if step > 0 {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            step -= 1
                        } label: {
                            Image(systemName: "chevron.backward")
                        }
                        .accessibilityLabel(L10n.quizBack)
                    }
                }
                if !finished {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(L10n.quizSkip) { finish(applying: false) }
                    }
                }
            }
        }
        .interactiveDismissDisabled()
        .presentationDetents([.large])
    }

    // MARK: Pages

    private var intro: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "headphones")
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(L10n.quizTitle)
                .font(.largeTitle.bold())
                .fixedSize(horizontal: false, vertical: true)
            Label(L10n.quizDuration, systemImage: "clock")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(L10n.quizIntro)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                step = 1
            } label: {
                Text(L10n.quizStart).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 8)
        }
    }

    private func question(_ question: QuizQuestion) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ProgressView(value: Double(step), total: Double(questions.count))
                .tint(.accentColor)
            Text(L10n.quizStep(step, questions.count))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(question.title)
                .font(.title2.bold())
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 10) {
                ForEach(question.options) { option in
                    optionButton(option, in: question)
                }
            }
        }
        .id(question.id)
        .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
    }

    private func optionButton(_ option: QuizOption, in question: QuizQuestion) -> some View {
        let selected = chosen[question.id] == option.id
        return Button {
            Haptics.shared.play(.select)
            chosen[question.id] = option.id
            step += 1
        } label: {
            HStack(spacing: 14) {
                Image(systemName: option.symbol)
                    .font(.title3)
                    .frame(width: 30)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(option.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var closing: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(L10n.quizDoneTitle)
                .font(.largeTitle.bold())
            Text(L10n.quizDoneText)
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                finish(applying: true)
            } label: {
                Text(L10n.quizFinish).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.top, 8)
        }
    }

    // MARK: Applying

    private func finish(applying: Bool) {
        if applying {
            Self.applyBestDefaults(settings)
            for question in questions {
                guard let answer = chosen[question.id], let option = question.options.first(where: { $0.id == answer }) else { continue }
                option.apply(settings)
            }
        }
        settings.onboardingDone = true
        Task { await app.settingsSync.push() }
        dismiss()
    }

    /// What every answer shares: the best sound the connection allows, levelled, and the
    /// immersive version where there is one.
    @MainActor
    private static func applyBestDefaults(_ settings: AppSettings) {
        settings.audioQualityWifi = .lossless
        settings.adaptiveQuality = true
        settings.loudnessNormalization = true
        settings.dolbyAtmos = true
        settings.smartVersionAlignment = true
        settings.syncedLyrics = true
    }

    /// Built on each read, so the questions are in the language the app is in now.
    private static var allQuestions: [QuizQuestion] { [
        QuizQuestion(id: "output", title: L10n.quizQOutput, options: [
            QuizOption(id: "airpods", symbol: "airpodspro", title: L10n.quizAAirpods, detail: L10n.quizAAirpodsDetail) { $0.spatialAudio = false },
            QuizOption(id: "headphones", symbol: "headphones", title: L10n.quizAHeadphones, detail: L10n.quizAHeadphonesDetail) { $0.spatialAudio = true },
            QuizOption(id: "speaker", symbol: "hifispeaker", title: L10n.quizASpeaker, detail: L10n.quizASpeakerDetail) { $0.spatialAudio = false },
        ]),
        QuizQuestion(id: "data", title: L10n.quizQData, options: [
            QuizOption(id: "unlimited", symbol: "infinity", title: L10n.quizAUnlimited, detail: L10n.quizAUnlimitedDetail) {
                $0.audioQualityCellular = .lossless
                $0.wifiOnlyDownloads = false
            },
            QuizOption(id: "limited", symbol: "chart.pie", title: L10n.quizALimited, detail: L10n.quizALimitedDetail) {
                $0.audioQualityCellular = .high
                $0.wifiOnlyDownloads = true
            },
            QuizOption(id: "wifi", symbol: "wifi", title: L10n.quizAWifi, detail: L10n.quizAWifiDetail) {
                $0.audioQualityCellular = .medium
                $0.wifiOnlyDownloads = true
            },
        ]),
        QuizQuestion(id: "transitions", title: L10n.quizQTransitions, options: [
            QuizOption(id: "automix", symbol: "sparkles", title: L10n.quizAAutomix, detail: L10n.quizAAutomixDetail) {
                $0.smartFadeEnabled = true
                $0.crossfadeSeconds = 0
            },
            QuizOption(id: "crossfade", symbol: "water.waves", title: L10n.quizACrossfade, detail: L10n.quizACrossfadeDetail) {
                $0.smartFadeEnabled = false
                $0.crossfadeSeconds = 5
            },
            QuizOption(id: "gapless", symbol: "arrow.right.to.line", title: L10n.quizAGapless, detail: L10n.quizAGaplessDetail) {
                $0.smartFadeEnabled = false
                $0.crossfadeSeconds = 0
            },
        ]),
        QuizQuestion(id: "videos", title: L10n.quizQVideos, options: [
            QuizOption(id: "audio", symbol: "music.note", title: L10n.quizAAudio, detail: L10n.quizAAudioDetail) { $0.preferMusicOnly = true },
            QuizOption(id: "video", symbol: "play.rectangle", title: L10n.quizAVideo, detail: L10n.quizAVideoDetail) { $0.preferMusicOnly = false },
        ]),
        QuizQuestion(id: "device", title: L10n.quizQDevice, options: [
            QuizOption(id: "recent", symbol: "iphone", title: L10n.quizARecent, detail: L10n.quizARecentDetail) {
                $0.automixPerformanceMode = .automatic
                $0.reduceDynamicBlur = false
                $0.reduceAnimation = false
            },
            QuizOption(id: "older", symbol: "iphone.gen1", title: L10n.quizAOlder, detail: L10n.quizAOlderDetail) {
                $0.automixPerformanceMode = .efficient
                $0.reduceDynamicBlur = true
                $0.reduceAnimation = true
            },
        ]),
    ] }
}
