import OpenWeightsKit
import SwiftUI

/// Settings › Backup: automatic iCloud backup, its status, and restore.
struct BackupSection: View {
    @Environment(AppModel.self) private var model
    @State private var restoring = false

    var body: some View {
        @Bindable var backup = model.backup
        Section {
            Toggle(isOn: $backup.enabled) { Label("Back up to iCloud", systemImage: "icloud") }
                .disabled(backup.status == .signedOut || backup.status == .unavailable)
            HStack(spacing: 12) {
                statusIcon
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.text)
                    if let sub = statusSub { Text(sub).font(.footnote).foregroundStyle(Palette.secondary) }
                }
            }
            .accessibilityElement(children: .combine)
            .padding(.vertical, 2)
            Button {
                if backup.status == .signedOut, let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                } else {
                    Task { await backup.backUp(model.db, manual: true) }
                }
            } label: {
                Text(actionTitle).frame(maxWidth: .infinity)
            }
            .buttonStyle(SecondaryButtonStyle(height: 44, fill: true))
            .disabled(backup.status == .backingUp || backup.status == .restoring || backup.status == .unavailable)
            .listRowBackground(Palette.surface)
            Button { restoring = true } label: {
                HStack { Text("Restore from a backup…").foregroundStyle(Palette.text); Spacer(); Image(systemName: "chevron.right").foregroundStyle(Palette.tertiary) }
            }
            .disabled(backup.status == .signedOut || backup.status == .unavailable)
        } header: { Text("Backup") } footer: {
            Text(backup.enabled
                 ? "Workouts, gyms, plans, settings and your assistant connection, saved to your private iCloud after each workout and once a day. The OpenWeights server never sees it. Keeps a week of backups, and always your largest one."
                 : "Backups are off. The ones already in iCloud stay there until you delete them in Settings › [your name] › iCloud › Manage Storage.")
        }
        .task { await backup.refresh() }
        .sheet(isPresented: $restoring) { RestoreSheet(fromSettings: true) }
    }

    @ViewBuilder var statusIcon: some View {
        switch model.backup.status {
        case .backingUp, .restoring, .unknown: ProgressView().frame(width: 24, height: 24)
        case .done: Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(Palette.done)
        case .never: Image(systemName: "minus.circle").font(.title2).foregroundStyle(Palette.secondary)
        case .failed, .signedOut, .unavailable: Image(systemName: "exclamationmark.circle.fill").font(.title2).foregroundStyle(Palette.danger)
        }
    }

    var statusTitle: String {
        switch model.backup.status {
        case .unknown: "Checking iCloud…"
        case .unavailable: "iCloud backup isn't set up in this build"
        case .signedOut: "Sign in to iCloud to back up"
        case .never: "Not backed up yet"
        case .backingUp: "Backing up…"
        case .restoring: "Restoring…"
        case .done(let d): "Backed up \(d.formatted(.relative(presentation: .named)))"
        case .failed: "Last backup didn't finish"
        }
    }

    var statusSub: String? {
        switch model.backup.status {
        case .signedOut: return "Settings › [your name] › iCloud"
        case .unavailable: return "Export everything below to keep a copy meanwhile."
        case .failed(let why): return why
        case .never: return model.backup.enabled ? "The first backup runs after your next workout, or now." : nil
        case .done:
            guard let e = model.backup.latest else { return nil }
            return "\(e.summary.workouts) workouts · \(e.summary.gyms) gym\(e.summary.gyms == 1 ? "" : "s") · \(ByteCountFormatter.string(fromByteCount: Int64(e.bytes), countStyle: .file))"
        default: return nil
        }
    }

    var actionTitle: String {
        switch model.backup.status {
        case .signedOut: "Open Settings"
        case .failed: "Try again"
        case .backingUp: "Backing up…"
        default: "Back up now"
        }
    }
}

/// Pick a backup and restore it. During onboarding it's the welcome offer; from Settings it
/// asks first, because it replaces what's on the phone.
struct RestoreSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let fromSettings: Bool
    var preloaded: [CloudBackup.Entry]? = nil
    @State private var entries: [CloudBackup.Entry]?
    @State private var selected: String?
    @State private var showAll = false
    @State private var confirm = false
    @State private var working = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: "icloud.and.arrow.down").font(.system(size: 40)).foregroundStyle(Palette.accentText)
                        Text(fromSettings ? "Restore a backup" : "Found a backup").font(.title2.bold())
                        Text(fromSettings
                             ? "Replaces everything on this iPhone with the backup you pick. What's here now is backed up first."
                             : "Restore it to pick up where you left off, assistant connection included.")
                            .font(.subheadline).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }
                if let entries {
                    if entries.isEmpty {
                        Text("No backups in this iCloud account yet.").foregroundStyle(Palette.secondary)
                    } else {
                        Section {
                            ForEach(showAll ? entries : Array(entries.prefix(3))) { e in
                                Button { selected = e.id } label: { row(e) }
                            }
                            if entries.count > 3 && !showAll {
                                Button("Older backups") { showAll = true }.foregroundStyle(Palette.accentText)
                            }
                        }
                    }
                } else {
                    HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
                }
                if let failure {
                    Text(failure).font(.footnote).foregroundStyle(Palette.danger)
                }
                if !fromSettings {
                    Section {} footer: {
                        Text("Starting fresh? Your backup stays in iCloud. Restore it anytime in Settings.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .screenBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if fromSettings {
                    ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
                }
            }
            .safeAreaBar(edge: .bottom) {
              VStack(spacing: 4) {
                Button {
                    if fromSettings { confirm = true } else { Task { await restore() } }
                } label: {
                    if working { ProgressView().tint(Palette.onAccent) } else { Text("Restore") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(selectedEntry == nil || working || selectedEntry.map(isNewer) == true)
                .padding(.horizontal, 20)
                // Restore and the way out sit together: the choice is made in one place.
                if !fromSettings {
                    Button("Start fresh instead") { dismiss() }
                        .font(.body.weight(.semibold)).foregroundStyle(Palette.secondary).frame(minHeight: 44)
                        .disabled(working)
                }
              }
              .padding(.bottom, 8)
            }
            .interactiveDismissDisabled(working)
            .alert("Replace this iPhone's data?", isPresented: $confirm, presenting: selectedEntry) { e in
                Button("Replace", role: .destructive) { Task { await restore() } }
                Button("Cancel", role: .cancel) {}
            } message: { e in
                Text("The \(phoneWorkouts) workouts here will be replaced by the backup from \(when(e.date)) (\(e.summary.workouts) workouts). This phone is backed up first.")
            }
            .task {
                if let preloaded { entries = preloaded } else { entries = (try? await model.backup.list()) ?? [] }
                selected = entries?.first?.id
            }
        }
    }

    var selectedEntry: CloudBackup.Entry? { entries?.first { $0.id == selected } }
    var phoneWorkouts: Int { (try? DatabaseBackup.summary(model.db).workouts) ?? 0 }

    func isNewer(_ e: CloudBackup.Entry) -> Bool { !AppDatabase.knows(schema: e.summary.schema) }

    func row(_ e: CloudBackup.Entry) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(when(e.date)).font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                Text(isNewer(e) ? "From a newer version (\(e.appVersion)). Update the app to restore it."
                     : "\(e.summary.workouts) workouts · \(e.summary.gyms) gym\(e.summary.gyms == 1 ? "" : "s") · \(e.device) · v\(e.appVersion)")
                    .font(.footnote).foregroundStyle(isNewer(e) ? Palette.warning : Palette.secondary)
            }
            Spacer()
            if selected == e.id { Image(systemName: "checkmark").font(.body.weight(.bold)).foregroundStyle(Palette.accentText) }
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected == e.id ? .isSelected : [])
    }

    func when(_ d: Date) -> String {
        Calendar.current.isDateInToday(d) ? "Today, \(d.formatted(date: .omitted, time: .shortened))"
            : Calendar.current.isDateInYesterday(d) ? "Yesterday, \(d.formatted(date: .omitted, time: .shortened))"
            : d.formatted(date: .abbreviated, time: .shortened)
    }

    func restore() async {
        guard let e = selectedEntry else { return }
        working = true
        failure = nil
        let ok = await model.restore(e)
        working = false
        if ok { dismiss() } else { failure = model.message }
    }
}
