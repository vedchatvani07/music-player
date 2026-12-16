/// All 13 Desktop animated lyric styles matching Desktop IDs & exact names 1:1.
enum LyricStyleId {
  ship('ship', 'Ship'),
  visual('visual', 'Visual'),
  codestyle('codestyle', 'Codestyle'),
  codestyleVisual('codestyle_visual', 'Codestyle Visual'),
  branches('branches', 'Branches'),
  web('web', 'Web'),
  constellation('constellation', 'Constellation'),
  nativeDesign('native', 'Native Design'),
  splitFlap('split_flap', 'Split-Flap'),
  redacted('redacted', 'Redacted'),
  glassLens('glass_lens', 'Glass Lens'),
  gravityDrop('gravity_drop', 'Gravity Drop'),
  hyperspace('hyperspace', 'HYPERSPACE');

  const LyricStyleId(this.storageId, this.displayName);

  final String storageId;
  final String displayName;

  static LyricStyleId sanitize(String? raw) {
    final clean = raw?.trim();
    if (clean == null ||
        clean.isEmpty ||
        clean == 'liquid_morph' ||
        clean == 'liquidMorph' ||
        clean == 'ink_water' ||
        clean == 'inkInWater' ||
        clean == 'ink_in_water' ||
        clean == 'starlight') {
      return LyricStyleId.nativeDesign;
    }
    for (final style in LyricStyleId.values) {
      if (style.storageId == clean || style.name == clean) {
        return style;
      }
    }
    return LyricStyleId.nativeDesign;
  }
}

/// Strategy for choosing which animated lyric style displays per song.
enum LyricSelectionMode {
  auto('auto', 'Auto-Variety'),
  fixed('fixed', 'Fixed Style');

  const LyricSelectionMode(this.storageId, this.label);

  final String storageId;
  final String label;

  static LyricSelectionMode fromStorage(String? raw) {
    if (raw?.trim() == 'fixed') return LyricSelectionMode.fixed;
    return LyricSelectionMode.auto;
  }
}
