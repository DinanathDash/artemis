// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

import ArtemisKit
import SwiftUI

/// what the capsules over a canvas show
@Observable final class EaselChrome {
    @ObservationIgnored weak var canvas: EaselCanvas?
    var tool = EaselCanvas.Tool.select
    var zoom: CGFloat = 1
    var canUndo = false
    var canRedo = false
    var isEmpty = true
    var color = EaselItem.Ink.ink
    var weight = EaselItem.weights[0]
}

extension View {
    func tooltip(_ text: String) -> some View { Easels.host.design.tooltip(AnyView(self), text) }

    /// a bar over the canvas: the bar look Capture has, in the page's ink
    fileprivate func overCanvas() -> some View {
        environment(\.barInk, .primary).environment(\.addonDesign, Easels.host.design).padding(12)
    }
}

/// Select, Text and the drawing tools, Add Pictures, then undo and redo
struct EaselTools: View {
    let model: EaselChrome
    private static let drawing: [(kind: EaselItem.Kind, symbol: String, label: String, key: String)] = [
        (.ink, "pencil.tip", "Pen", "P"), (.box, "square", "Box", "R"), (.oval, "circle", "Oval", "O"), (.line, "line.diagonal", "Line", "L"),
        (.arrow, "arrow.up.right", "Arrow", "A"),
    ]

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                BarGroup {
                    BarButton("cursorarrow", "Select", keys: ["V"], isOn: model.tool == .select) { model.canvas?.tool = .select }
                    BarButton("textformat", "Text", keys: ["T"], isOn: model.tool == .text) { model.canvas?.tool = .text }
                    ForEach(Self.drawing, id: \.kind) { tool in
                        BarButton(tool.symbol, tool.label, keys: [tool.key], isOn: model.tool == .draw(tool.kind)) { model.canvas?.tool = .draw(tool.kind) }
                    }
                }
                BarGroup { BarButton("photo.badge.plus", "Add Pictures…") { model.canvas?.choosePictures() } }
                BarGroup {
                    BarButton("arrow.uturn.backward", "Undo", keys: ["⌘", "Z"]) { model.canvas?.easel.undo() }
                        .disabled(!model.canUndo)
                    BarButton("arrow.uturn.forward", "Redo", keys: ["⇧", "⌘", "Z"]) { model.canvas?.easel.redo() }
                        .disabled(!model.canRedo)
                }
            }
        }
        .animation(Motion.hover, value: model.tool)
        .overCanvas()
    }
}

/// the colour and weight new drawing takes, and the selected drawing with it
struct EaselInks: View {
    let model: EaselChrome

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                BarGroup {
                    ForEach(EaselItem.Ink.allCases, id: \.self) { ink in
                        BarDot(Color(nsColor: ink.color), ink.rawValue.capitalized, isOn: model.color == ink) { model.canvas?.setInk(ink) }
                    }
                }
                BarGroup {
                    ForEach(EaselItem.weights, id: \.self) { weight in
                        Button { model.canvas?.setInk(weight: weight) } label: { Capsule().frame(width: 16, height: weight).modifier(BarFace(isOn: model.weight == weight)) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(Int(weight)) Point Line")
                            .accessibilityAddTraits(model.weight == weight ? .isSelected : [])
                    }
                }
            }
        }
        .overCanvas()
    }
}

struct EaselShare: View {
    let model: EaselChrome

    var body: some View {
        BarGroup { BarButton("square.and.arrow.up", "Share and Export") { model.canvas.map { $0.showExportMenu(from: $0.sharer) } } }
            .disabled(model.isEmpty)
            .overCanvas()
    }
}

struct EaselZoom: View {
    let model: EaselChrome

    var body: some View {
        BarGroup {
            BarButton("minus", "Zoom Out", keys: ["⌘", "-"]) { model.canvas.map { $0.setZoom($0.zoom / 1.25) } }
            Button {
                model.canvas?.zoomToFit()
            } label: {
                Text("\(Int((model.zoom * 100).rounded()))%")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.primary.opacity(0.85))
                    .frame(width: 44, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tooltip("Zoom to Fit")
            BarButton("plus", "Zoom In", keys: ["⌘", "+"]) { model.canvas.map { $0.setZoom($0.zoom * 1.25) } }
        }
        .overCanvas()
    }
}
