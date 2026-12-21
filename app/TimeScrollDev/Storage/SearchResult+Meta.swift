extension SearchResult {
  /// A hit without its text; the text is loaded later for the hits that need it.
  init(meta: SnapshotMeta) {
    self.init(id: meta.id, startedAtMs: meta.startedAtMs, endedAtMs: meta.endedAtMs, path: meta.path,
              appBundleId: meta.appBundleId, appName: meta.appName, thumbPath: meta.thumbPath,
              captureKind: meta.captureKind, audioSourceKind: meta.audioSourceKind,
              audioAssetId: meta.audioAssetId, audioDurationMs: meta.audioDurationMs, content: "",
              displayKey: meta.displayKey)
  }
}
