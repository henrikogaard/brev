/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the conditions in the LICENSE file.
 */

import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

/// The event editor sheet: create and edit for timed and all-day
/// events across Google Calendar and writable CalDAV (ADR-0072 #7).
///
/// The view owns a CalendarEventDraft it edits in place; saving goes
/// through CalendarEditingModel so capability checks, provider
/// dispatch, and conflict mapping stay out of the view. Repeating
/// events ask for a scope (all events / this and future) before the
/// mutation commits. Attendee edits disclose that the provider
/// notifies them.
public struct CalendarEventEditorView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.timeZone) private var timeZone
    /// The weekday toggle's circle, scaled with Dynamic Type.
    @ScaledMetric(relativeTo: .callout) private var weekdayCircleSize: CGFloat = 36

    /// The editing model that owns writable targets and mutations.
    let editing: CalendarEditingModel
    /// Called after a successful save or delete so the browser reloads.
    let onSaved: () async -> Void

    @State private var draft: CalendarEventDraft
    @State private var phrase = SchedulePhrase()
    /// The cached event being edited, when editing — drives the
    /// recurring-scope prompt and stays fixed for the sheet's life.
    private let editedEvent: PIMEvent?
    @State private var pendingScopeSave = false
    /// The scope of a save that waits for the user, because it undoes single dates of the series.
    @State private var scopeToConfirm: CalendarRecurringEditScope?
    @State private var newAttendee = ""
    /// Inline feedback when the attendee field rejects a non-address.
    @State private var attendeeError: String?
    /// Whether the Drive attach sheet is showing (#14).
    @State private var isShowingDriveAttach = false
    /// Reminder offsets the picker offers, in minutes.
    private static let reminderOptions = [0, 5, 10, 15, 30, 60, 120, 1440]

    /// Opens the editor for a new event.
    public init(
        editing: CalendarEditingModel,
        start: Date,
        onSaved: @escaping () async -> Void = {}
    ) {
        self.editing = editing
        self.onSaved = onSaved
        _draft = State(initialValue: CalendarEventDraft(start: start))
        editedEvent = nil
    }

    /// Opens the editor for an existing cached event.
    public init(
        editing: CalendarEditingModel,
        event: PIMEvent,
        onSaved: @escaping () async -> Void = {}
    ) {
        self.editing = editing
        self.onSaved = onSaved
        _draft = State(initialValue: CalendarEventDraft(event: event))
        editedEvent = event
    }

    /// Opens the editor for a specific occurrence row of a cached event,
    /// preserving the occurrence's original boundary for single-occurrence
    /// and this-and-future edits.
    public init(
        editing: CalendarEditingModel,
        occurrence: PIMEventOccurrence,
        onSaved: @escaping () async -> Void = {}
    ) {
        self.editing = editing
        self.onSaved = onSaved
        _draft = State(initialValue: CalendarEventDraft(occurrence: occurrence))
        editedEvent = occurrence.event
    }

    /// Opens the editor on a caller-built draft — for example a
    /// "Create Event from Message" pre-fill (#10). The draft must be a
    /// create draft (no provider identity); editing an existing event
    /// still goes through the event initializer.
    public init(
        editing: CalendarEditingModel,
        draft: CalendarEventDraft,
        onSaved: @escaping () async -> Void = {}
    ) {
        self.editing = editing
        self.onSaved = onSaved
        _draft = State(initialValue: draft)
        editedEvent = nil
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                    // Save failures surface at the top of the form so a
                    // conflict on a long event is visible without
                    // scrolling to the notes section.
                    if let lastError = editing.lastError {
                        BrevInlineStatus(
                            message: lastError,
                            tone: .danger,
                            lineLimit: nil
                        )
                    }
                    basicsSection
                    schedulingSection
                    if !draft.isAllDay {
                        timeZoneField
                    }
                    repeatSection
                    targetSection
                    locationField
                    conferenceSection
                    attendeesSection
                    remindersSection
                    attachmentsSection
                    notesSection
                }
                .padding(BrevSpacing.lg)
            }
            .background(theme.bgPrimary.color)
            .navigationTitle(
                draft.isEditing
                    ? String(localized: "Edit Event", bundle: .module)
                    : String(localized: "New Event", bundle: .module)
            )
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { toolbarContent }
            .confirmationDialog(
                recurringPromptTitle,
                isPresented: $pendingScopeSave,
                titleVisibility: .visible
            ) {
                ForEach(
                    saveScopes,
                    id: \.self
                ) { scope in
                    Button(scope.title) {
                        Task { await save(scope: scope) }
                    }
                }
                Button(
                    String(localized: "Cancel", bundle: .module),
                    role: .cancel
                ) {}
            } message: {
                Text(String(
                    localized:
                    "This is a repeating event. Choose whether your change applies only to this occurrence, this and future events, or all events.",
                    bundle: .module
                ))
            }
            .alert(
                String(localized: "Changes to Single Dates Can Be Lost", bundle: .module),
                isPresented: Binding(get: { scopeToConfirm != nil }, set: { if !$0 { scopeToConfirm = nil } }),
                presenting: scopeToConfirm
            ) { scope in
                Button(String(localized: "Save Anyway", bundle: .module), role: .destructive) {
                    Task { await commitSave(scope: scope) }
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: { _ in
                Text(String(
                    localized:
                    "Some dates of this repeating event were changed or deleted individually. Saving can reset the changed dates and bring back the deleted ones.",
                    bundle: .module
                ))
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
        // Swiped away meanwhile, the editor could neither ask nor show an error, and the change would be gone.
        .interactiveDismissDisabled(editing.isSaving)
        .onAppear {
            // Never move an edit to a different calendar by default.
            if !draft.isEditing, editing.target(for: draft.targetCollectionID) == nil {
                draft.targetCollectionID = editing.defaultTarget?
                    .collection.id
            }
        }
    }

    private var recurringPromptTitle: String {
        String(localized: "Save changes to this event?", bundle: .module)
    }

    // MARK: - Sections

    private var basicsSection: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            TextField(
                String(localized: "Title", bundle: .module),
                text: $draft.summary
            )
            .textFieldStyle(.plain)
            .brevFont(.title)
            .foregroundStyle(theme.textPrimary.color)
            Toggle(
                String(localized: "All day", bundle: .module),
                isOn: Binding(get: { draft.isAllDay }, set: { draft.setAllDay($0, timeZone: timeZone) })
            )
            .toggleStyle(.switch)
        }
    }

    private var schedulingSection: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            if !draft.isEditing, !draft.isAllDay {
                SchedulePhraseField(phrase: $phrase) { date in
                    draft.applySuggestedStart(date)
                }
            }
            DatePicker(
                String(localized: "Starts", bundle: .module),
                selection: Binding(get: { draft.start }, set: { date in
                    draft.start = date
                    if draft.isAllDay, draft.end <= date { draft.lastDay = date }
                }),
                displayedComponents: draft.isAllDay
                    ? [.date]
                    : [.date, .hourAndMinute]
            )
            DatePicker(
                String(localized: "Ends", bundle: .module),
                selection: draft.isAllDay ? $draft.lastDay : $draft.end,
                in: draft.start...,
                displayedComponents: draft.isAllDay
                    ? [.date]
                    : [.date, .hourAndMinute]
            )
        }
        .environment(\.timeZone, draft.isAllDay ? .gmt : timeZone)
        .onChange(of: draft.start) { phrase = SchedulePhrase() }
        .onChange(of: draft.isAllDay) { phrase = SchedulePhrase() }
    }

    private var timeZoneField: some View {
        LabeledContent(
            String(localized: "Time zone", bundle: .module)
        ) {
            TextField(
                String(
                    localized: "Local (floating)",
                    bundle: .module
                ),
                text: $draft.timeZoneIdentifier
            )
            .multilineTextAlignment(.trailing)
            #if os(iOS)
                .autocapitalization(.none)
            #endif
                .disableAutocorrection(true)
        }
    }

    @ViewBuilder
    private var repeatSection: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Picker(
                String(localized: "Repeat", bundle: .module),
                selection: $draft.repeatFrequency
            ) {
                ForEach(
                    CalendarEventDraft.RepeatFrequency.allCases,
                    id: \.self
                ) { frequency in
                    Text(frequency.title).tag(frequency)
                }
            }
            if draft.repeats {
                Stepper(
                    String(
                        localized:
                        "Every \(draft.repeatInterval)",
                        bundle: .module
                    ),
                    value: $draft.repeatInterval,
                    in: 1 ... 99
                )
                if draft.repeatFrequency == .weekly {
                    weekdayPicker
                }
                Picker(
                    String(localized: "Ends", bundle: .module),
                    selection: $draft.repeatEnd
                ) {
                    ForEach(
                        CalendarEventDraft.RepeatEnd.allCases,
                        id: \.self
                    ) { end in
                        Text(end.title).tag(end)
                    }
                }
                switch draft.repeatEnd {
                case .never:
                    EmptyView()
                case .onDate:
                    DatePicker(
                        String(localized: "End date", bundle: .module),
                        selection: $draft.repeatUntil,
                        in: draft.start...,
                        displayedComponents: [.date]
                    )
                    .environment(\.timeZone, draft.isAllDay ? .gmt : timeZone)
                case .afterCount:
                    Stepper(
                        String(
                            localized:
                            "\(draft.repeatCount) times",
                            bundle: .module
                        ),
                        value: $draft.repeatCount,
                        in: 1 ... 999
                    )
                }
            }
        }
    }

    /// Weekday toggles for weekly repeats — the start day is always
    /// implied, so the picker adds extra days.
    private var weekdayPicker: some View {
        HStack(spacing: BrevSpacing.xxs) {
            ForEach(ICSParser.Weekday.allCases, id: \.self) { day in
                let selected = draft.repeatWeekdays.contains(day)
                Button {
                    if selected {
                        draft.repeatWeekdays.remove(day)
                    } else {
                        draft.repeatWeekdays.insert(day)
                    }
                } label: {
                    weekdayLabel(day, selected: selected)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(weekdayName(day))
                .accessibilityAddTraits(
                    selected ? .isSelected : []
                )
            }
        }
    }

    /// The weekday toggle's face. iOS shows the localized initial in a
    /// full-height touch target (audit P3); macOS keeps the ICS code.
    @ViewBuilder
    private func weekdayLabel(_ day: ICSParser.Weekday, selected: Bool) -> some View {
        #if os(iOS)
        Text(String(weekdayName(day).prefix(1)).uppercased())
            .brevFont(.callout)
            .lineLimit(1)
            .frame(width: weekdayCircleSize, height: weekdayCircleSize)
            .background(
                Circle().fill(selected ? theme.accent.color : theme.bgSecondary.color)
            )
            .foregroundStyle(selected ? theme.onAccent.color : theme.textPrimary.color)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        #else
        Text(day.rawValue)
            .brevFont(.caption)
            .frame(width: 30, height: 30)
            .background(
                Circle().fill(selected ? theme.accent.color : theme.bgSecondary.color)
            )
            .foregroundStyle(selected ? theme.onAccent.color : theme.textPrimary.color)
        #endif
    }

    private func weekdayName(_ day: ICSParser.Weekday) -> String {
        switch day {
        case .monday:
            String(localized: "Monday", bundle: .module)
        case .tuesday:
            String(localized: "Tuesday", bundle: .module)
        case .wednesday:
            String(localized: "Wednesday", bundle: .module)
        case .thursday:
            String(localized: "Thursday", bundle: .module)
        case .friday:
            String(localized: "Friday", bundle: .module)
        case .saturday:
            String(localized: "Saturday", bundle: .module)
        case .sunday:
            String(localized: "Sunday", bundle: .module)
        }
    }

    private var targetSection: some View {
        Picker(
            String(localized: "Calendar", bundle: .module),
            selection: $draft.targetCollectionID
        ) {
            ForEach(editing.targets) { target in
                Text(target.title)
                    .tag(Optional(target.collection.id))
            }
        }
        .disabled(draft.isEditing && editing.targets.count < 2)
    }

    private var locationField: some View {
        LabeledContent(
            String(localized: "Location", bundle: .module)
        ) {
            TextField(
                String(localized: "Add a place", bundle: .module),
                text: $draft.location
            )
            .multilineTextAlignment(.trailing)
        }
    }

    /// Conference controls (#13): a synced conference renders
    /// read-only — provider-assigned data the editor never mutates —
    /// while a Google target without one offers Meet creation. Other
    /// providers get no control: CalDAV cannot create conferences.
    @ViewBuilder
    private var conferenceSection: some View {
        if let conference = draft.conference,
           !conference.isCreationRequest {
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                Label(
                    conference.name
                        ?? String(
                            localized: "Video call",
                            bundle: .module
                        ),
                    systemImage: "video"
                )
                .brevFont(.subheadline)
                .foregroundStyle(theme.textSecondary.color)
                if conference.status == .pending {
                    Text(
                        String(
                            localized:
                            "The video call is being created and appears after the next sync.",
                            bundle: .module
                        )
                    )
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                } else if conference.status == .failure {
                    Text(
                        String(
                            localized:
                            "The provider could not create the video call. The event itself is saved.",
                            bundle: .module
                        )
                    )
                    .brevFont(.caption)
                    .foregroundStyle(theme.danger.color)
                }
            }
        } else if editing.target(for: draft.targetCollectionID)?
            .source.provider == .google {
            Toggle(
                String(
                    localized: "Add Google Meet video call",
                    bundle: .module
                ),
                isOn: conferenceToggle
            )
            .toggleStyle(.switch)
        }
    }

    /// Two-way binding onto the create intent; switching off drops a
    /// pending request so a failed creation can be retried (#13).
    private var conferenceToggle: Binding<Bool> {
        Binding(
            get: {
                draft.requestsConference
                    || draft.conference?.isCreationRequest == true
            },
            set: { on in
                draft.requestsConference = on
                if !on, draft.conference?.isCreationRequest == true {
                    draft.conference = nil
                }
            }
        )
    }

    private var attendeesSection: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Label(
                String(localized: "Attendees", bundle: .module),
                systemImage: "person.2"
            )
            .brevFont(.subheadline)
            .foregroundStyle(theme.textSecondary.color)
            ForEach(
                Array(draft.attendeeEmails.enumerated()),
                id: \.offset
            ) { index, email in
                HStack(spacing: BrevSpacing.sm) {
                    Text(email)
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                    Spacer()
                    Button {
                        draft.attendeeEmails.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                            .foregroundStyle(theme.danger.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        String(
                            localized: "Remove \(email)",
                            bundle: .module
                        )
                    )
                }
            }
            HStack(spacing: BrevSpacing.sm) {
                TextField(
                    String(
                        localized: "name@example.com",
                        bundle: .module
                    ),
                    text: $newAttendee
                )
                #if os(iOS)
                .keyboardType(.emailAddress)
                .autocapitalization(.none)
                #endif
                .disableAutocorrection(true)
                .onSubmit(addAttendee)
                Button {
                    addAttendee()
                } label: {
                    Image(systemName: "plus.circle")
                        .foregroundStyle(theme.accent.color)
                }
                .buttonStyle(.plain)
                .disabled(
                    newAttendee.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ).isEmpty
                )
                .accessibilityLabel(
                    String(localized: "Add attendee", bundle: .module)
                )
            }
            .onChange(of: newAttendee) { attendeeError = nil }
            if let attendeeError {
                Text(attendeeError)
                    .brevFont(.caption)
                    .foregroundStyle(theme.danger.color)
            }
            if !draft.attendeeEmails.isEmpty {
                Text(String(
                    localized:
                    "The provider may notify attendees when you save.",
                    bundle: .module
                ))
                .brevFont(.caption)
                .foregroundStyle(theme.textTertiary.color)
            }
        }
    }

    private func addAttendee() {
        let email = newAttendee.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !email.isEmpty else { return }
        guard RecipientAddressValidator.isLikelyEmailAddress(email) else {
            attendeeError = String(
                localized: "Enter a full email address, like name@example.com.",
                bundle: .module
            )
            return
        }
        attendeeError = nil
        draft.attendeeEmails.append(email)
        newAttendee = ""
    }

    private var remindersSection: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Label(
                String(localized: "Reminders", bundle: .module),
                systemImage: "bell"
            )
            .brevFont(.subheadline)
            .foregroundStyle(theme.textSecondary.color)
            ForEach(
                Array(draft.reminderMinutes.enumerated()),
                id: \.offset
            ) { index, minutes in
                HStack(spacing: BrevSpacing.sm) {
                    Text(reminderLabel(minutes))
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                    Spacer()
                    Button {
                        draft.reminderMinutes.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                            .foregroundStyle(theme.danger.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        String(
                            localized: "Remove reminder",
                            bundle: .module
                        )
                    )
                }
            }
            Menu {
                ForEach(Self.reminderOptions, id: \.self) { minutes in
                    Button(reminderLabel(minutes)) {
                        if !draft.reminderMinutes.contains(minutes) {
                            draft.reminderMinutes.append(minutes)
                            draft.reminderMinutes.sort()
                        }
                    }
                }
            } label: {
                Label(
                    String(localized: "Add reminder", bundle: .module),
                    systemImage: "plus.circle"
                )
                .brevFont(.body)
                .foregroundStyle(theme.accent.color)
            }
            #if os(macOS)
            .menuIndicator(.hidden)
            #endif
        }
    }

    private func reminderLabel(_ minutes: Int) -> String {
        switch minutes {
        case 0:
            String(localized: "At start", bundle: .module)
        case 1440:
            String(localized: "1 day before", bundle: .module)
        case let m where m >= 60:
            String(
                localized: "\(m / 60) hours before",
                bundle: .module
            )
        default:
            String(
                localized: "\(minutes) minutes before",
                bundle: .module
            )
        }
    }

    /// Drive link attachments (#14): listed with a remove action and
    /// an add button when the target source's linked Gmail account
    /// can present the picker.
    private var attachmentsSection: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Label(
                String(localized: "Attachments", bundle: .module),
                systemImage: "paperclip"
            )
            .brevFont(.subheadline)
            .foregroundStyle(theme.textSecondary.color)
            ForEach(
                Array(draft.attachments.enumerated()),
                id: \.offset
            ) { index, attachment in
                HStack(spacing: BrevSpacing.sm) {
                    Image(systemName: "link")
                        .foregroundStyle(theme.accent.color)
                    Text(attachment.title ?? attachment.url)
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        draft.attachments.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                            .foregroundStyle(theme.danger.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        String(
                            localized: "Remove attachment",
                            bundle: .module
                        )
                    )
                }
            }
            if let accountID = editing.driveAttachAccountID(
                for: draft.targetCollectionID
            ), let driveFeature = editing.driveFeature {
                Button {
                    isShowingDriveAttach = true
                } label: {
                    Label(
                        String(
                            localized: "Attach from Google Drive",
                            bundle: .module
                        ),
                        systemImage: "plus.circle"
                    )
                    .brevFont(.body)
                    .foregroundStyle(theme.accent.color)
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $isShowingDriveAttach) {
                    GoogleDriveEventAttachSheet(
                        accountID: accountID,
                        feature: driveFeature
                    ) { attachment in
                        draft.attachments.append(attachment)
                    }
                }
            }
        }
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Label(
                String(localized: "Notes", bundle: .module),
                systemImage: "text.alignleft"
            )
            .brevFont(.subheadline)
            .foregroundStyle(theme.textSecondary.color)
            TextEditor(text: $draft.notes)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .frame(minHeight: 96)
                .scrollContentBackground(.hidden)
                .background(theme.bgSecondary.color)
                .clipShape(
                    RoundedRectangle(cornerRadius: BrevRadius.sm)
                )
        }
    }

    // MARK: - Toolbar + actions

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Cancel", bundle: .module)) {
                dismiss()
            }
            .disabled(editing.isSaving)
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(
                draft.isEditing
                    ? String(localized: "Save", bundle: .module)
                    : String(localized: "Add", bundle: .module)
            ) {
                requestSave()
            }
            .disabled(!draft.isValid || editing.isSaving || phrase.isPending)
        }
    }

    private var saveScopes: [CalendarRecurringEditScope] {
        guard let event = editedEvent else { return [] }
        return editing.availableScopes(for: event)
    }

    /// Save entry point: recurring edits ask for the scope first when multiple
    /// scopes apply; an already-detached exception updates that occurrence
    /// directly.
    private func requestSave() {
        let scopes = saveScopes
        if scopes.count > 1 {
            pendingScopeSave = true
        } else if let onlyScope = scopes.first {
            Task { await commitSave(scope: onlyScope) }
        } else {
            Task { await commitSave(scope: nil) }
        }
    }

    /// Asks before a save that would undo earlier changes to single dates.
    private func save(scope: CalendarRecurringEditScope) async {
        if await editing.undoesSingleDates(saving: draft, scope: scope) {
            scopeToConfirm = scope
        } else {
            await commitSave(scope: scope)
        }
    }

    private func commitSave(
        scope: CalendarRecurringEditScope?
    ) async {
        do {
            _ = try await editing.save(draft, scope: scope)
            await onSaved()
            dismiss()
        } catch {
            // The model already surfaced the error text inline.
        }
    }
}
