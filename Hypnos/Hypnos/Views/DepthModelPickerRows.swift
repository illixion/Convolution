//
//  DepthModelPickerRows.swift
//  Hypnos
//
//  The AI 3D depth-model choices for a player's View Mode menu: the installed
//  models of one pipeline (Real-Time or Pre-Process) as checkmarked rows, and
//  the variants not installed yet as downloads. The video window's menu and
//  the film player's both show them, so a model is picked where the 3D is
//  being watched.
//

import RAVEMedia
import RAVEUI
import SwiftUI

private extension DepthModelRole {
    /// The rows' section header.
    var menuTitle: String {
        switch self {
        case .realtime: String(localized: "Depth Model (Real-Time)")
        case .preprocess: String(localized: "Depth Model (Pre-Process)")
        }
    }
}

/// The installed depth models of one pipeline, as rows of a popover.
struct DepthModelPickerRows: View {
    let role: DepthModelRole
    /// Closes the popover the rows are in; called before the choice is made.
    let close: () -> Void
    @Environment(AppModel.self) private var appModel
    @State private var depthModels = DepthModelManager.shared

    private var preference: String {
        switch role {
        case .realtime: appModel.realtimeDepthModelName
        case .preprocess: appModel.preprocessDepthModelName
        }
    }

    /// The model shown as selected: the explicit preference if it's
    /// installed, otherwise the first installed one (what the loader falls
    /// back to).
    private var effectiveName: String {
        if !preference.isEmpty, depthModels.installedNames.contains(preference) { return preference }
        return depthModels.installedNames.first ?? ""
    }

    var body: some View {
        Divider()
        PlayerPopoverSectionHeader(role.menuTitle)
        ForEach(depthModels.installedNames, id: \.self) { name in
            Button {
                close()
                switch role {
                case .realtime: appModel.realtimeDepthModelName = name
                case .preprocess: appModel.preprocessDepthModelName = name
                }
            } label: {
                PlayerChoiceRow(DepthModelManager.displayName(for: name), isChecked: effectiveName == name)
            }
        }
    }
}

/// The offered depth models not installed yet, once for both pipelines.
struct DepthModelDownloadRows: View {
    @State private var depthModels = DepthModelManager.shared

    var body: some View {
        let missing = DepthModelManager.variants.filter { !depthModels.isInstalled($0) }
        if !missing.isEmpty {
            Divider()
            PlayerPopoverSectionHeader(String(localized: "More Depth Models"))
        }
        ForEach(missing) { variant in
            Button {
                Task { await depthModels.download(variant) }
            } label: {
                Label(
                    depthModels.isDownloading(variant)
                        ? "Downloading \(variant.displayName)…"
                        : "Download \(variant.displayName)",
                    systemImage: "arrow.down.circle"
                )
            }
            .disabled(depthModels.isDownloading(variant))
        }
    }
}
