import SwiftUI

/// Observes the pipeline so the transcript re-renders; PopoverView itself stays a
/// plain value-in view.
struct RootView: View {
    @ObservedObject var pipeline: Pipeline

    var body: some View {
        PopoverView(settings: .shared,
                    monitor: pipeline.monitor,
                    adController: pipeline.adController,
                    modelManager: pipeline.modelManager,
                    finalizedText: pipeline.finalizedText,
                    volatileText: pipeline.volatileText)
    }
}
