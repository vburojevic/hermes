#!/usr/bin/env python3
"""Build-time UX overlays for HermesNext (keeps upstream Git tree untouched)."""
import argparse
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]


def warning(message):
    print(f"::warning::HermesNext UX overlay: {message}", file=sys.stderr)


def _apply_atomic_patches(file_patches, label):
    """Apply (path, [(expected, replacement), ...]) atomically across one or more files."""
    staged = []
    for path, patches in file_patches:
        if not path.is_file():
            warning(f"{label}: {path.name} missing; keeping upstream")
            return False
        updated = path.read_text()
        for idx, (expected, replacement) in enumerate(patches, start=1):
            if updated.count(expected) != 1:
                warning(f"{label}: anchor #{idx} in {path.name} changed; keeping upstream")
                return False
            updated = updated.replace(expected, replacement, 1)
        staged.append((path, updated))
    for path, content in staged:
        path.write_text(content)
    return True


def apply_apps_and_tools_cancel_fix(root):
    """Ignore CancellationError in AppsAndToolsModel refresh/load paths so pull-to-refresh or quick dismiss never flashes a false error."""
    target = root / "App/Model/AppsAndToolsModel.swift"
    patches = [
        (
            "            appsError = nil\n"
            "        } catch {\n"
            "            if ConnectorErrorReason(error: error) == .needsNousAuth {",
            "            appsError = nil\n"
            "        } catch is CancellationError {\n"
            "            return\n"
            "        } catch {\n"
            "            if ConnectorErrorReason(error: error) == .needsNousAuth {",
        ),
        (
            "            } else {\n"
            "                appsBlock = .signIn\n"
            "            }\n"
            "        } catch {\n"
            "            appsBlock = .signIn\n"
            "            appsError = .appsUnread(error, gateway: gatewayName)\n"
            "        }",
            "            } else {\n"
            "                appsBlock = .signIn\n"
            "            }\n"
            "        } catch is CancellationError {\n"
            "            return\n"
            "        } catch {\n"
            "            appsBlock = .signIn\n"
            "            appsError = .appsUnread(error, gateway: gatewayName)\n"
            "        }",
        ),
        (
            "                presetsError = nil\n"
            "            } catch {\n"
            '                presetsError = .pluginList(error, what: String(localized: "the suggested MCP servers"), gateway: gatewayName, stale: !presets.isEmpty)\n'
            "            }\n"
            "        } catch {\n"
            '            serversError = .pluginList(error, what: String(localized: "MCP servers"), gateway: gatewayName, stale: !gatewayServers.isEmpty)\n'
            "        }",
            "                presetsError = nil\n"
            "            } catch is CancellationError {\n"
            "                return\n"
            "            } catch {\n"
            '                presetsError = .pluginList(error, what: String(localized: "the suggested MCP servers"), gateway: gatewayName, stale: !presets.isEmpty)\n'
            "            }\n"
            "        } catch is CancellationError {\n"
            "            return\n"
            "        } catch {\n"
            '            serversError = .pluginList(error, what: String(localized: "MCP servers"), gateway: gatewayName, stale: !gatewayServers.isEmpty)\n'
            "        }",
        ),
        (
            "                catalogPlugins = try await client.catalogPlugins()\n"
            "            } catch {\n"
            '                pluginsDetailsError = .pluginList(error, what: String(localized: "the plugin catalog"), gateway: gatewayName, stale: true)\n'
            "            }",
            "                catalogPlugins = try await client.catalogPlugins()\n"
            "            } catch is CancellationError {\n"
            "                return\n"
            "            } catch {\n"
            '                pluginsDetailsError = .pluginList(error, what: String(localized: "the plugin catalog"), gateway: gatewayName, stale: true)\n'
            "            }",
        ),
        (
            "                skills = try await client.skillNames()\n"
            "            } catch {\n"
            "                // Each plugin keeps the tools and skills it listed last.",
            "                skills = try await client.skillNames()\n"
            "            } catch is CancellationError {\n"
            "                return\n"
            "            } catch {\n"
            "                // Each plugin keeps the tools and skills it listed last.",
        ),
        (
            "            pluginAdds = adds\n"
            "        } catch {\n"
            '            pluginsError = .pluginList(error, what: String(localized: "plugins"), gateway: gatewayName, stale: !gatewayPlugins.isEmpty)\n'
            "        }",
            "            pluginAdds = adds\n"
            "        } catch is CancellationError {\n"
            "            return\n"
            "        } catch {\n"
            '            pluginsError = .pluginList(error, what: String(localized: "plugins"), gateway: gatewayName, stale: !gatewayPlugins.isEmpty)\n'
            "        }",
        ),
        (
            "            gatewayToolsets = try await client.toolsets()\n"
            "            toolsetsError = nil\n"
            "        } catch {\n"
            '            toolsetsError = .pluginList(error, what: String(localized: "toolsets"), gateway: gatewayName, stale: !gatewayToolsets.isEmpty)\n'
            "        }",
            "            gatewayToolsets = try await client.toolsets()\n"
            "            toolsetsError = nil\n"
            "        } catch is CancellationError {\n"
            "            return\n"
            "        } catch {\n"
            '            toolsetsError = .pluginList(error, what: String(localized: "toolsets"), gateway: gatewayName, stale: !gatewayToolsets.isEmpty)\n'
            "        }",
        ),
    ]
    return _apply_atomic_patches([(target, patches)], "apps and tools cancel fix")


def apply_relative_time_localization(root):
    """Localize shortRelative minute/hour suffixes so zh-Hans lists do not mix Chinese and English."""
    target = root / "App/Support/Formatting.swift"
    patches = [
        (
            '        if interval < 3600 { return "\\(Int(interval / 60))m" }\n'
            '        if Calendar.current.isDateInToday(date) { return "\\(Int(interval / 3600))h" }',
            '        if interval < 3600 { return String(localized: "\\(Int(interval / 60))m") }\n'
            '        if Calendar.current.isDateInToday(date) { return String(localized: "\\(Int(interval / 3600))h") }',
        ),
    ]
    return _apply_atomic_patches([(target, patches)], "relative time localization")


def apply_composer_attachment_send_race(root):
    """Track in-flight photo/file loads and wait before sending so text and attachments stay in one message (#57)."""
    conv = root / "App/Model/ConversationModel.swift"
    composer = root / "App/Views/Composer/ComposerView.swift"

    conv_patches = [
        (
            "    var attachments: [ImageAttachment] = []\n"
            "    /// Documents going with the next message.\n"
            "    var files: [FileAttachment] = []",
            "    var attachments: [ImageAttachment] = []\n"
            "    /// Number of photos/files currently being loaded or transcoded into the draft.\n"
            "    private(set) var pendingAttachmentLoads = 0\n"
            "    @ObservationIgnored private var deferredSendTask: Task<Void, Never>?\n"
            "    /// Documents going with the next message.\n"
            "    var files: [FileAttachment] = []\n"
            "\n"
            "    func beginAttachmentLoad(count: Int = 1) {\n"
            "        guard count > 0 else { return }\n"
            "        pendingAttachmentLoads += count\n"
            "    }\n"
            "\n"
            "    func endAttachmentLoad(count: Int = 1) {\n"
            "        guard count > 0 else { return }\n"
            "        pendingAttachmentLoads = max(0, pendingAttachmentLoads - count)\n"
            "    }\n"
            "\n"
            "    private func cancelDeferredSend() {\n"
            "        deferredSendTask?.cancel()\n"
            "        deferredSendTask = nil\n"
            "    }",
        ),
        (
            "    func send() {\n"
            "        if let target = helperSteerTarget, hasDraftText {",
            "    func send() {\n"
            "        if pendingAttachmentLoads > 0 {\n"
            "            if deferredSendTask == nil {\n"
            "                let problemsBefore = attachProblems.count\n"
            "                let draftSnapshot = draft\n"
            "                let editingID = editingQueued?.original.id\n"
            "                deferredSendTask = Task { @MainActor [weak self] in\n"
            "                    let deadline = ContinuousClock.now + .seconds(5)\n"
            "                    while let self, !Task.isCancelled, self.pendingAttachmentLoads > 0, ContinuousClock.now < deadline {\n"
            "                        try? await Task.sleep(for: .milliseconds(50))\n"
            "                    }\n"
            "                    guard let self, !Task.isCancelled else { return }\n"
            "                    self.deferredSendTask = nil\n"
            "                    guard self.draft == draftSnapshot, self.editingQueued?.original.id == editingID else { return }\n"
            "                    guard self.attachProblems.count == problemsBefore else { return }\n"
            "                    guard self.pendingAttachmentLoads == 0 else {\n"
            '                        self.addReceipt(String(localized: "Not sent · attachments are still loading. Try sending again."), symbol: "info.circle")\n'
            "                        return\n"
            "                    }\n"
            "                    self.send()\n"
            "                }\n"
            "            }\n"
            "            return\n"
            "        }\n"
            "        if let target = helperSteerTarget, hasDraftText {",
        ),
        (
            "    func sendFollowUp(_ mode: FollowUpMode? = nil) {\n"
            "        guard editingQueued != nil || canSendFollowUp else { return }",
            "    func sendFollowUp(_ mode: FollowUpMode? = nil) {\n"
            "        if pendingAttachmentLoads > 0 {\n"
            "            if deferredSendTask == nil {\n"
            "                let problemsBefore = attachProblems.count\n"
            "                let draftSnapshot = draft\n"
            "                let editingID = editingQueued?.original.id\n"
            "                deferredSendTask = Task { @MainActor [weak self] in\n"
            "                    let deadline = ContinuousClock.now + .seconds(5)\n"
            "                    while let self, !Task.isCancelled, self.pendingAttachmentLoads > 0, ContinuousClock.now < deadline {\n"
            "                        try? await Task.sleep(for: .milliseconds(50))\n"
            "                    }\n"
            "                    guard let self, !Task.isCancelled else { return }\n"
            "                    self.deferredSendTask = nil\n"
            "                    guard self.draft == draftSnapshot, self.editingQueued?.original.id == editingID else { return }\n"
            "                    guard self.attachProblems.count == problemsBefore else { return }\n"
            "                    guard self.pendingAttachmentLoads == 0 else {\n"
            '                        self.addReceipt(String(localized: "Not sent · attachments are still loading. Try sending again."), symbol: "info.circle")\n'
            "                        return\n"
            "                    }\n"
            "                    self.sendFollowUp(mode)\n"
            "                }\n"
            "            }\n"
            "            return\n"
            "        }\n"
            "        guard editingQueued != nil || canSendFollowUp else { return }",
        ),
        (
            "    func editQueued(_ item: QueuedFollowUp) {\n"
            "        guard rowActions(for: item).edit else { return }",
            "    func editQueued(_ item: QueuedFollowUp) {\n"
            "        guard rowActions(for: item).edit else { return }\n"
            "        cancelDeferredSend()",
        ),
        (
            "    func cancelEditingQueued() {\n"
            "        guard editingQueued != nil else { return }",
            "    func cancelEditingQueued() {\n"
            "        cancelDeferredSend()\n"
            "        guard editingQueued != nil else { return }",
        ),
        (
            "    func cancelAll() {\n"
            "        deliveryWatch?.cancel()",
            "    func cancelAll() {\n"
            "        cancelDeferredSend()\n"
            "        deliveryWatch?.cancel()",
        ),
    ]

    composer_patches = [
        (
            "        .onChange(of: photoSelection) { _, items in\n"
            "            guard !items.isEmpty else { return }\n"
            "            photoSelection = []\n"
            "            Task {\n"
            "                for item in items {\n"
            "                    // A photo that didn't load is said, never dropped (`docs/errors.md` §10.1).\n"
            "                    await conversation.attachPicture(try? await item.loadTransferable(type: Data.self))\n"
            "                }\n"
            "            }\n"
            "        }",
            "        .onChange(of: photoSelection) { _, items in\n"
            "            guard !items.isEmpty else { return }\n"
            "            photoSelection = []\n"
            "            conversation.beginAttachmentLoad(count: items.count)\n"
            "            Task {\n"
            "                for item in items {\n"
            "                    defer { conversation.endAttachmentLoad() }\n"
            "                    // A photo that didn't load is said, never dropped (`docs/errors.md` §10.1).\n"
            "                    await conversation.attachPicture(try? await item.loadTransferable(type: Data.self))\n"
            "                }\n"
            "            }\n"
            "        }",
        ),
        (
            "            case .success(let urls):\n"
            "                Task { await conversation.attachFiles(urls) }",
            "            case .success(let urls):\n"
            "                conversation.beginAttachmentLoad(count: urls.count)\n"
            "                Task {\n"
            "                    defer { conversation.endAttachmentLoad(count: urls.count) }\n"
            "                    await conversation.attachFiles(urls)\n"
            "                }",
        ),
        (
            "            CameraPicker { data in\n"
            "                Task { await conversation.attachPicture(data) }\n"
            "            }",
            "            CameraPicker { data in\n"
            "                conversation.beginAttachmentLoad()\n"
            "                Task {\n"
            "                    defer { conversation.endAttachmentLoad() }\n"
            "                    await conversation.attachPicture(data)\n"
            "                }\n"
            "            }",
        ),
        (
            "            if !conversation.attachments.isEmpty {\n"
            "                AttachmentStrip(attachments: $conversation.attachments)",
            "            if !conversation.attachments.isEmpty || conversation.pendingAttachmentLoads > 0 {\n"
            "                AttachmentStrip(attachments: $conversation.attachments, pendingCount: conversation.pendingAttachmentLoads)",
        ),
        (
            "        Task {\n"
            "            for image in images {\n"
            "                // Encoded off the main thread: a full-size photo took a noticeable moment.\n"
            "                #if os(iOS)\n"
            "                let data = await Task.detached(priority: .userInitiated, operation: { image.pngData() }).value\n"
            "                #else\n"
            "                let data = image.tiffRepresentation\n"
            "                #endif\n"
            "                await conversation.attachPicture(data)\n"
            "            }\n"
            "        }",
            "        conversation.beginAttachmentLoad(count: images.count)\n"
            "        Task {\n"
            "            for image in images {\n"
            "                defer { conversation.endAttachmentLoad() }\n"
            "                // Encoded off the main thread: a full-size photo took a noticeable moment.\n"
            "                #if os(iOS)\n"
            "                let data = await Task.detached(priority: .userInitiated, operation: { image.pngData() }).value\n"
            "                #else\n"
            "                let data = image.tiffRepresentation\n"
            "                #endif\n"
            "                await conversation.attachPicture(data)\n"
            "            }\n"
            "        }",
        ),
        (
            '            Button("Paste", systemImage: "doc.on.clipboard") {\n'
            "                let data = Pasteboard.imageData()\n"
            "                Task { await conversation.attachPicture(data) }\n"
            "            }",
            '            Button("Paste", systemImage: "doc.on.clipboard") {\n'
            "                let data = Pasteboard.imageData()\n"
            "                conversation.beginAttachmentLoad()\n"
            "                Task {\n"
            "                    defer { conversation.endAttachmentLoad() }\n"
            "                    await conversation.attachPicture(data)\n"
            "                }\n"
            "            }",
        ),
        (
            "struct AttachmentStrip: View {\n"
            "    @Binding var attachments: [ImageAttachment]",
            "struct AttachmentStrip: View {\n"
            "    @Binding var attachments: [ImageAttachment]\n"
            "    var pendingCount: Int = 0",
        ),
        (
            "                        .transition(.scale.combined(with: .opacity))\n"
            "                }\n"
            "            }\n"
            "        }\n"
            "    }\n"
            "}",
            "                        .transition(.scale.combined(with: .opacity))\n"
            "                }\n"
            "                ForEach(0..<pendingCount, id: \\.self) { _ in\n"
            "                    RoundedRectangle(cornerRadius: 14, style: .continuous)\n"
            "                        .fill(Theme.surface)\n"
            "                        .frame(width: 64, height: 64)\n"
            "                        .overlay {\n"
            "                            ProgressView()\n"
            "                                .controlSize(.small)\n"
            "                        }\n"
            '                        .accessibilityLabel("Loading image")\n'
            "                        .transition(.scale.combined(with: .opacity))\n"
            "                }\n"
            "            }\n"
            "        }\n"
            "    }\n"
            "}",
        ),
        (
            "            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {\n"
            "                _ = provider.loadObject(ofClass: URL.self) { url, error in\n"
            "                    Task { @MainActor in\n"
            "                        if let url {\n"
            "                            await conversation.attachFiles([url])\n"
            "                        } else {\n"
            "                            conversation.attachProblems.append(.attachPickFailed(error))\n"
            "                        }\n"
            "                    }\n"
            "                }\n"
            "            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {\n"
            "                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in\n"
            "                    Task { @MainActor in await conversation.attachPicture(data, name: name) }\n"
            "                }\n"
            "            }",
            "            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {\n"
            "                Task { @MainActor in conversation.beginAttachmentLoad() }\n"
            "                _ = provider.loadObject(ofClass: URL.self) { url, error in\n"
            "                    Task { @MainActor in\n"
            "                        defer { conversation.endAttachmentLoad() }\n"
            "                        if let url {\n"
            "                            await conversation.attachFiles([url])\n"
            "                        } else {\n"
            "                            conversation.attachProblems.append(.attachPickFailed(error))\n"
            "                        }\n"
            "                    }\n"
            "                }\n"
            "            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {\n"
            "                Task { @MainActor in conversation.beginAttachmentLoad() }\n"
            "                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in\n"
            "                    Task { @MainActor in\n"
            "                        defer { conversation.endAttachmentLoad() }\n"
            "                        await conversation.attachPicture(data, name: name)\n"
            "                    }\n"
            "                }\n"
            "            }",
        ),
    ]

    return _apply_atomic_patches(
        [(conv, conv_patches), (composer, composer_patches)],
        "composer attachment send race",
    )


def apply_edit_queued_draft_restore(root):
    """Preserve draft attachments, files, and skills when editing a queued follow-up message (#58)."""
    conv = root / "App/Model/ConversationModel.swift"
    patches = [
        (
            "    @ObservationIgnored private var stashedDraft: (text: String, references: [MessageReference], quotes: QuotedReply.Draft)?",
            "    @ObservationIgnored private var stashedDraft: (text: String, references: [MessageReference], quotes: QuotedReply.Draft, attachments: [ImageAttachment], files: [FileAttachment], skills: [String])?",
        ),
        (
            "        if hasDraftText || !replyingTo.isEmpty { stashedDraft = (draft, draftReferences, replyingTo) }",
            "        if hasDraftText || !replyingTo.isEmpty || !attachments.isEmpty || !files.isEmpty || !skills.isEmpty {\n"
            "            stashedDraft = (draft, draftReferences, replyingTo, attachments, files, skills)\n"
            "        }",
        ),
        (
            "    private func restoreStashedDraft() {\n"
            "        guard let stashed = stashedDraft else { return }\n"
            "        stashedDraft = nil\n"
            "        draft = stashed.text\n"
            "        draftReferences = MessageParts.valid(stashed.references, in: stashed.text)\n"
            "        replyingTo = replyingTo.merging(stashed.quotes)\n"
            "    }",
            "    private func restoreStashedDraft() {\n"
            "        guard let stashed = stashedDraft else { return }\n"
            "        stashedDraft = nil\n"
            "        draft = stashed.text\n"
            "        draftReferences = MessageParts.valid(stashed.references, in: stashed.text)\n"
            "        replyingTo = replyingTo.merging(stashed.quotes)\n"
            "        attachments = stashed.attachments\n"
            "        files = stashed.files\n"
            "        skills = stashed.skills\n"
            "    }",
        ),
    ]
    return _apply_atomic_patches([(conv, patches)], "edit queued draft restore")


def apply_gateway_scoped_queue_key(root):
    """Scope normal-chat queue and outbox storage keys by gateway UUID to prevent cross-gateway collisions."""
    conv = root / "App/Model/ConversationModel.swift"
    ws = root / "App/Model/BotWorkspace.swift"

    conv_patches = [
        (
            "    private var queueKey: String? {\n"
            '        if let botName, let roster { return "bot-\\(roster.botID.uuidString)-\\(botName)" }\n'
            "        return stableKey ?? waitingChat?.key\n"
            "    }",
            "    static func scopedQueueKey(gatewayID: UUID?, stableKey: String) -> String {\n"
            "        guard let gatewayID else { return stableKey }\n"
            '        return "gw-\\(gatewayID.uuidString)-\\(stableKey)"\n'
            "    }\n"
            "\n"
            "    private var queueKey: String? {\n"
            '        if let botName, let roster { return "bot-\\(roster.botID.uuidString)-\\(botName)" }\n'
            "        if let stableKey { return Self.scopedQueueKey(gatewayID: workspace?.id, stableKey: stableKey) }\n"
            "        return waitingChat?.key\n"
            "    }",
        ),
        (
            "        if let key = session?.stableID {\n"
            '            goal = UserDefaults.standard.string(forKey: "goal.\\(key)")\n'
            "            queue = FollowUpQueueStore.load(key: key)\n"
            "            keptFromBefore = FollowUpQueueStore.loadOutbox(key: key)\n"
            "        }",
            "        if let key = session?.stableID {\n"
            '            goal = UserDefaults.standard.string(forKey: "goal.\\(key)")\n'
            "            let scoped = Self.scopedQueueKey(gatewayID: workspace.id, stableKey: key)\n"
            "            var loadedQueue = FollowUpQueueStore.load(key: scoped)\n"
            "            var loadedOutbox = FollowUpQueueStore.loadOutbox(key: scoped)\n"
            "            if loadedQueue.isEmpty && loadedOutbox.isEmpty {\n"
            "                let legacyQueue = FollowUpQueueStore.load(key: key)\n"
            "                let legacyOutbox = FollowUpQueueStore.loadOutbox(key: key)\n"
            "                if !legacyQueue.isEmpty {\n"
            "                    let migrated = legacyQueue.map { item -> QueuedFollowUp in\n"
            "                        var copy = item\n"
            "                        copy.isHeld = true\n"
            "                        return copy\n"
            "                    }\n"
            "                    FollowUpQueueStore.save(migrated, key: scoped)\n"
            "                    let verified = FollowUpQueueStore.load(key: scoped)\n"
            "                    if !verified.isEmpty {\n"
            "                        loadedQueue = verified\n"
            "                        FollowUpQueueStore.save([], key: key)\n"
            "                    } else {\n"
            "                        loadedQueue = migrated\n"
            "                    }\n"
            "                }\n"
            "                if !legacyOutbox.isEmpty {\n"
            "                    FollowUpQueueStore.saveOutbox(legacyOutbox, key: scoped)\n"
            "                    let verifiedOutbox = FollowUpQueueStore.loadOutbox(key: scoped)\n"
            "                    if !verifiedOutbox.isEmpty {\n"
            "                        loadedOutbox = verifiedOutbox\n"
            "                        FollowUpQueueStore.saveOutbox([], key: key)\n"
            "                    } else {\n"
            "                        loadedOutbox = legacyOutbox\n"
            "                    }\n"
            "                }\n"
            "            }\n"
            "            queue = loadedQueue\n"
            "            keptFromBefore = loadedOutbox\n"
            "        }",
        ),
        (
            "    private func waitingChatCreated(_ stored: String) {\n"
            "        guard var chat = waitingChat else { return }\n"
            "        let before = chat.outboxKey\n"
            "        chat.created(stored)\n"
            "        waitingChat = chat\n"
            "        guard before != stored else { return }\n"
            "        if !queue.isEmpty {\n"
            "            FollowUpQueueStore.save([], key: before)\n"
            "            FollowUpQueueStore.save(queue, key: stored)\n"
            "        }\n"
            "        if delivery == .waiting {\n"
            "            FollowUpQueueStore.saveOutbox([], key: before)\n"
            "            saveOutbox()\n"
            "        }\n"
            "        keepWaitingChat()\n"
            "    }",
            "    private func waitingChatCreated(_ stored: String) {\n"
            "        guard var chat = waitingChat else { return }\n"
            "        let before = chat.sessionID.map { Self.scopedQueueKey(gatewayID: workspace?.id, stableKey: $0) } ?? chat.key\n"
            "        let scopedStored = Self.scopedQueueKey(gatewayID: workspace?.id, stableKey: stored)\n"
            "        chat.created(stored)\n"
            "        waitingChat = chat\n"
            "        guard before != scopedStored else { return }\n"
            "        if !queue.isEmpty {\n"
            "            FollowUpQueueStore.save([], key: before)\n"
            "            FollowUpQueueStore.save(queue, key: scopedStored)\n"
            "        }\n"
            "        if delivery == .waiting {\n"
            "            FollowUpQueueStore.saveOutbox([], key: before)\n"
            "            saveOutbox()\n"
            "        }\n"
            "        keepWaitingChat()\n"
            "    }",
        ),
        (
            "        for key in Set([chat.key, chat.outboxKey]) {\n"
            "            FollowUpQueueStore.save([], key: key)\n"
            "            FollowUpQueueStore.saveOutbox([], key: key)\n"
            "        }",
            "        let scopedOutbox = chat.sessionID.map { Self.scopedQueueKey(gatewayID: workspace?.id, stableKey: $0) } ?? chat.key\n"
            "        for key in Set([chat.key, scopedOutbox]) {\n"
            "            FollowUpQueueStore.save([], key: key)\n"
            "            FollowUpQueueStore.saveOutbox([], key: key)\n"
            "        }",
        ),
    ]

    ws_patches = [
        (
            "            case .send:\n"
            "                guard let message = FollowUpQueueStore.loadOutbox(key: chat.outboxKey).first?.message else { continue }\n"
            "                let queue = FollowUpQueueStore.load(key: chat.outboxKey)\n"
            "                let resent = chat.resent\n"
            "                if chat.outboxKey != resent.key {\n"
            "                    // Kept under its own key again: the chat Hermes made over the socket was never\n"
            "                    // stored, and one made over the API server is asked for under the same id.\n"
            "                    FollowUpQueueStore.saveOutbox([OutboxItem(message: message, sentAt: chat.sentAt)], key: resent.key)\n"
            "                    FollowUpQueueStore.save(queue, key: resent.key)\n"
            "                    FollowUpQueueStore.saveOutbox([], key: chat.outboxKey)\n"
            "                    FollowUpQueueStore.save([], key: chat.outboxKey)\n"
            "                }",
            "            case .send:\n"
            "                let scopedKey = chat.sessionID.map { ConversationModel.scopedQueueKey(gatewayID: id, stableKey: $0) } ?? chat.key\n"
            "                let legacyKey = chat.outboxKey\n"
            "                let activeKey: String\n"
            "                let message: QueuedFollowUp\n"
            "                if let scopedMsg = FollowUpQueueStore.loadOutbox(key: scopedKey).first?.message {\n"
            "                    activeKey = scopedKey\n"
            "                    message = scopedMsg\n"
            "                } else if legacyKey != scopedKey, let legacyMsg = FollowUpQueueStore.loadOutbox(key: legacyKey).first?.message {\n"
            "                    activeKey = legacyKey\n"
            "                    message = legacyMsg\n"
            "                } else {\n"
            "                    continue\n"
            "                }\n"
            "                let queue = FollowUpQueueStore.load(key: activeKey)\n"
            "                let resent = chat.resent\n"
            "                if activeKey != resent.key {\n"
            "                    // Kept under its own key again: the chat Hermes made over the socket was never\n"
            "                    // stored, and one made over the API server is asked for under the same id.\n"
            "                    FollowUpQueueStore.saveOutbox([OutboxItem(message: message, sentAt: chat.sentAt)], key: resent.key)\n"
            "                    FollowUpQueueStore.save(queue, key: resent.key)\n"
            "                    FollowUpQueueStore.saveOutbox([], key: activeKey)\n"
            "                    FollowUpQueueStore.save([], key: activeKey)\n"
            "                }",
        ),
        (
            "        // What waited to go in it goes with it.\n"
            "        FollowUpQueueStore.save([], key: session.stableID)\n"
            "        FollowUpQueueStore.saveOutbox([], key: session.stableID)",
            "        // What waited to go in it goes with it.\n"
            "        let scopedQueueKey = ConversationModel.scopedQueueKey(gatewayID: bot.id, stableKey: session.stableID)\n"
            "        FollowUpQueueStore.save([], key: scopedQueueKey)\n"
            "        FollowUpQueueStore.saveOutbox([], key: scopedQueueKey)",
        ),
    ]

    return _apply_atomic_patches(
        [(conv, conv_patches), (ws, ws_patches)],
        "gateway scoped queue key",
    )


def apply_persist_queue_paused(root):
    """Persist user-initiated queuePaused state across app relaunches so stopped queues do not auto-send (#61)."""
    conv = root / "App/Model/ConversationModel.swift"
    ws = root / "App/Model/BotWorkspace.swift"

    conv_patches = [
        (
            "            guard queue != oldValue, let queueKey else { return }\n"
            "            FollowUpQueueStore.save(queue, key: queueKey)",
            "            guard queue != oldValue, let queueKey else { return }\n"
            "            FollowUpQueueStore.save(queue, key: queueKey)\n"
            "            if queue.isEmpty {\n"
            "                if queuePaused { queuePaused = false }\n"
            "                Self.saveQueuePaused(false, key: queueKey)\n"
            "            }",
        ),
        (
            "    /// Stop was pressed: the queue waits for a Send instead of draining.\n"
            "    private(set) var queuePaused = false",
            "    private static func loadQueuePaused(key: String) -> Bool {\n"
            '        UserDefaults.standard.bool(forKey: "hermesnext.queuePaused.\\(key)")\n'
            "    }\n"
            "\n"
            "    private static func saveQueuePaused(_ paused: Bool, key: String) {\n"
            '        let storageKey = "hermesnext.queuePaused.\\(key)"\n'
            "        if paused {\n"
            "            UserDefaults.standard.set(true, forKey: storageKey)\n"
            "        } else {\n"
            "            UserDefaults.standard.removeObject(forKey: storageKey)\n"
            "        }\n"
            "    }\n"
            "\n"
            "    /// Stop was pressed: the queue waits for a Send instead of draining.\n"
            "    private(set) var queuePaused = false {\n"
            "        didSet {\n"
            "            guard queuePaused != oldValue, let queueKey else { return }\n"
            "            Self.saveQueuePaused(queuePaused && !queue.isEmpty, key: queueKey)\n"
            "        }\n"
            "    }",
        ),
        (
            "        if let queueKey {\n"
            "            FollowUpQueueStore.save([], key: queueKey)\n"
            "            FollowUpQueueStore.saveOutbox([], key: queueKey)\n"
            "        }",
            "        if let queueKey {\n"
            "            FollowUpQueueStore.save([], key: queueKey)\n"
            "            FollowUpQueueStore.saveOutbox([], key: queueKey)\n"
            "            Self.saveQueuePaused(false, key: queueKey)\n"
            "        }",
        ),
        (
            "        // The chat's own model, not the one this device last picked for new chats.\n"
            "        sessionRowReported(model: session?.model)",
            "        if !queue.isEmpty, let queueKey {\n"
            "            queuePaused = Self.loadQueuePaused(key: queueKey)\n"
            "        }\n"
            "        // The chat's own model, not the one this device last picked for new chats.\n"
            "        sessionRowReported(model: session?.model)",
        ),
        (
            '        self.queue = FollowUpQueueStore.load(key: "bot-\\(roster.botID.uuidString)-\\(botName)")\n'
            '        self.keptFromBefore = FollowUpQueueStore.loadOutbox(key: "bot-\\(roster.botID.uuidString)-\\(botName)")',
            '        let botQueueKey = "bot-\\(roster.botID.uuidString)-\\(botName)"\n'
            "        self.queue = FollowUpQueueStore.load(key: botQueueKey)\n"
            "        self.keptFromBefore = FollowUpQueueStore.loadOutbox(key: botQueueKey)\n"
            "        if !self.queue.isEmpty {\n"
            "            self.queuePaused = Self.loadQueuePaused(key: botQueueKey)\n"
            "        }",
        ),
    ]

    ws_patches = [
        (
            "        if selection == .session(session.stableID) {\n"
            "            closeSelection()\n"
            "        }",
            '        UserDefaults.standard.removeObject(forKey: "hermesnext.queuePaused.gw-\\(bot.id.uuidString)-\\(session.stableID)")\n'
            '        UserDefaults.standard.removeObject(forKey: "hermesnext.queuePaused.\\(session.stableID)")\n'
            "        if selection == .session(session.stableID) {\n"
            "            closeSelection()\n"
            "        }",
        ),
    ]

    return _apply_atomic_patches(
        [(conv, conv_patches), (ws, ws_patches)],
        "persist queue paused",
    )


def apply_queue_store_safe_write(root):
    """Ensure FollowUpQueueStore.write commits all blobs and queue.json atomically before pruning old blobs (#65)."""
    target = root / "App/Model/FollowUps.swift"
    patches = [
        (
            "        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)\n"
            '        var keep: Set<String> = ["queue.json"]\n'
            "        let isOutbox = root == outboxes\n"
            "        let entries = items.map { outboxItem in\n"
            "            let item = outboxItem.message\n"
            "            let images = item.images.map { image -> String in\n"
            '                let name = "\\(image.id.uuidString).jpg"\n'
            "                keep.insert(name)\n"
            "                let url = folder.appending(path: name)\n"
            "                if !manager.fileExists(atPath: url.path) { try? image.jpegData.write(to: url) }\n"
            "                return name\n"
            "            }\n"
            "            let files = item.files.map { file -> StoredFile in\n"
            '                let blob = "\\(file.id.uuidString).blob"\n'
            "                keep.insert(blob)\n"
            "                let url = folder.appending(path: blob)\n"
            "                if !manager.fileExists(atPath: url.path) { try? file.data.write(to: url) }\n"
            "                return StoredFile(name: file.name, blob: blob)\n"
            "            }\n"
            "            return Entry(id: item.id, text: item.text, parts: item.parts, skills: item.skills, images: images, files: files,\n"
            "                         sentAt: isOutbox ? outboxItem.sentAt : nil, knownNewestID: isOutbox ? outboxItem.knownNewestID : nil,\n"
            "                         held: item.isHeld ? true : nil, note: item.note?.storedKey)\n"
            "        }\n"
            "        if let data = try? JSONEncoder().encode(entries) {\n"
            '            try? data.write(to: folder.appending(path: "queue.json"), options: .atomic)\n'
            "        }\n"
            "        // Attachments of items that left.\n"
            "        for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] where !keep.contains(name) {\n"
            "            try? manager.removeItem(at: folder.appending(path: name))\n"
            "        }",
            "        do {\n"
            "            try manager.createDirectory(at: folder, withIntermediateDirectories: true)\n"
            "        } catch {\n"
            "            return\n"
            "        }\n"
            '        var keep: Set<String> = ["queue.json"]\n'
            "        let isOutbox = root == outboxes\n"
            "        var entries: [Entry] = []\n"
            "        do {\n"
            "            for outboxItem in items {\n"
            "                let item = outboxItem.message\n"
            "                var images: [String] = []\n"
            "                for image in item.images {\n"
            '                    let name = "\\(image.id.uuidString).jpg"\n'
            "                    keep.insert(name)\n"
            "                    let url = folder.appending(path: name)\n"
            "                    if !manager.fileExists(atPath: url.path) {\n"
            "                        try image.jpegData.write(to: url, options: .atomic)\n"
            "                    }\n"
            "                    images.append(name)\n"
            "                }\n"
            "                var files: [StoredFile] = []\n"
            "                for file in item.files {\n"
            '                    let blob = "\\(file.id.uuidString).blob"\n'
            "                    keep.insert(blob)\n"
            "                    let url = folder.appending(path: blob)\n"
            "                    if !manager.fileExists(atPath: url.path) {\n"
            "                        try file.data.write(to: url, options: .atomic)\n"
            "                    }\n"
            "                    files.append(StoredFile(name: file.name, blob: blob))\n"
            "                }\n"
            "                entries.append(Entry(id: item.id, text: item.text, parts: item.parts, skills: item.skills, images: images, files: files,\n"
            "                                     sentAt: isOutbox ? outboxItem.sentAt : nil, knownNewestID: isOutbox ? outboxItem.knownNewestID : nil,\n"
            "                                     held: item.isHeld ? true : nil, note: item.note?.storedKey))\n"
            "            }\n"
            "            let data = try JSONEncoder().encode(entries)\n"
            '            try data.write(to: folder.appending(path: "queue.json"), options: .atomic)\n'
            "        } catch {\n"
            "            return\n"
            "        }\n"
            "        // Attachments of items that left (only pruned after blobs and queue.json commit cleanly).\n"
            "        for name in (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] where !keep.contains(name) {\n"
            "            try? manager.removeItem(at: folder.appending(path: name))\n"
            "        }",
        ),
    ]
    return _apply_atomic_patches([(target, patches)], "queue store safe write")


def apply(root):
    return {
        "apps_and_tools_cancel_fix": apply_apps_and_tools_cancel_fix(root),
        "relative_time_localization": apply_relative_time_localization(root),
        "composer_attachment_send_race": apply_composer_attachment_send_race(root),
        "edit_queued_draft_restore": apply_edit_queued_draft_restore(root),
        "gateway_scoped_queue_key": apply_gateway_scoped_queue_key(root),
        "persist_queue_paused": apply_persist_queue_paused(root),
        "queue_store_safe_write": apply_queue_store_safe_write(root),
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--report", type=pathlib.Path)
    args = parser.parse_args()
    result = apply(ROOT)
    print(json.dumps(result))
    if args.report:
        args.report.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()
