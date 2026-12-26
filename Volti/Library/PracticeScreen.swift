import Charts
import SwiftUI

/// Le temps passé à jouer sur cet iPad : aujourd'hui, la série en cours, les derniers jours, les morceaux.
struct PracticeScreen: View {
    @Environment(AppModel.self) private var app
    @State private var length = 7

    private var goal: Double { Double(app.preferences.value.dailyGoal) * 60 }

    var body: some View {
        @Bindable var preferences = app.preferences
        let summary = app.library.practice(days: length)
        List {
            Section {
                HStack(spacing: 24) {
                    GoalRing(seconds: summary.today, goal: goal).frame(width: 112, height: 112)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(todayText(summary)).font(.engraved(.title2))
                        if summary.streak > 1 {
                            Label("\(summary.streak) jours d'affilée", systemImage: "flame").foregroundStyle(Color.crayonRouge)
                        }
                    }
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
                Stepper(value: $preferences.value.dailyGoal, in: 0...240, step: 5) {
                    LabeledContent("Objectif par jour") { Text(app.preferences.value.dailyGoal == 0 ? "Aucun" : "\(app.preferences.value.dailyGoal) min").monospacedDigit() }
                }
            }
            Section {
                Picker("Période", selection: $length) {
                    Text("7 jours").tag(7)
                    Text("30 jours").tag(30)
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                chart(summary)
                LabeledContent("Total") { Text(summary.total.minutes).monospacedDigit() }
            }
            if !summary.pieces.isEmpty {
                Section("Morceaux travaillés") {
                    ForEach(summary.pieces.prefix(20)) { piece in
                        if let score = app.library.scores[piece.score] {
                            Button { app.open(score) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(score.title).lineLimit(1)
                                        if !score.composer.isEmpty { Text(score.composer).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    Spacer()
                                    Text(piece.seconds.minutes).monospacedDigit().foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .navigationTitle("Mon travail")
    }

    private func todayText(_ s: PracticeSummary) -> String {
        if s.today < PracticeSummary.minimum { return "Pas encore joué aujourd'hui" }
        return goal > 0 && s.today >= goal ? "Objectif du jour atteint" : "\(s.today.minutes) aujourd'hui"
    }

    private func chart(_ s: PracticeSummary) -> some View {
        Chart {
            ForEach(s.days) { day in
                BarMark(x: .value("Jour", day.date, unit: .day), y: .value("Minutes", day.seconds / 60))
                    .foregroundStyle(Color.crayonBleu)
                    .cornerRadius(3)
            }
            if goal > 0 {
                RuleMark(y: .value("Objectif", goal / 60))
                    .foregroundStyle(Color.crayonRouge.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: length > 7 ? 7 : 1)) { _ in
                AxisValueLabel(format: length > 7 ? .dateTime.day().month(.abbreviated) : .dateTime.weekday(.abbreviated), centered: length <= 7)
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine()
                AxisValueLabel { if let m = value.as(Double.self) { Text("\(Int(m)) min") } }
            }
        }
        .chartYScale(domain: 0...max((s.days.map(\.seconds).max() ?? 0) / 60, goal / 60 * 1.15, 10))
        .frame(height: 210)
        .padding(.vertical, 6)
        .accessibilityLabel("Temps de travail par jour")
    }
}

private struct GoalRing: View {
    let seconds: Double
    let goal: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.crayonBleu.opacity(0.16), lineWidth: 11)
            Circle().trim(from: 0, to: goal > 0 ? min(seconds / goal, 1) : 0)
                .stroke(Color.crayonBleu, style: StrokeStyle(lineWidth: 11, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text("\(Int(seconds / 60))").font(.title.weight(.semibold)).monospacedDigit()
                Text("min").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(6)
    }
}

extension Double {
    /// Une durée en secondes, dite simplement : « 45 min », « 2 h 05 ».
    var minutes: String {
        let m = Int((self / 60).rounded(.down))
        return m < 60 ? "\(m) min" : String(format: "%d h %02d", m / 60, m % 60)
    }
}
