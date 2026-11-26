import { describe, it, expect, beforeEach } from 'vitest';
import { useUIStore } from '../useUIStore';

describe('UI Store & Theme State Management', () => {
  beforeEach(() => {
    // Reset to defaults
    useUIStore.setState({
      themePalette: 'chameleon',
      backgroundStyle: 'ambient',
      isSidebarCollapsed: false,
    });
  });

  it('should initialize with default ambient background and chameleon theme', () => {
    const state = useUIStore.getState();
    expect(state.themePalette).toBe('chameleon');
    expect(state.backgroundStyle).toBe('ambient');
  });

  it('should update theme palette to another ambient theme', () => {
    useUIStore.getState().setThemePalette('cyberpunk');
    expect(useUIStore.getState().themePalette).toBe('cyberpunk');
  });

  it('should toggle sidebar collapse correctly', () => {
    expect(useUIStore.getState().isSidebarCollapsed).toBe(false);
    useUIStore.getState().toggleSidebar();
    expect(useUIStore.getState().isSidebarCollapsed).toBe(true);
    useUIStore.getState().toggleSidebar();
    expect(useUIStore.getState().isSidebarCollapsed).toBe(false);
  });

  it('should update backgroundStyle to matte', () => {
    useUIStore.getState().setBackgroundStyle('matte');
    expect(useUIStore.getState().backgroundStyle).toBe('matte');
  });

  it('should manage visualizer visibility and mode', () => {
    useUIStore.getState().openVisualizer();
    expect(useUIStore.getState().isVisualizerOpen).toBe(true);
    useUIStore.getState().setVisualizerMode('radial');
    expect(useUIStore.getState().visualizerMode).toBe('radial');
    useUIStore.getState().closeVisualizer();
    expect(useUIStore.getState().isVisualizerOpen).toBe(false);
  });

  it('should toggle settings modal open and closed', () => {
    expect(useUIStore.getState().isSettingsModalOpen).toBe(false);
    useUIStore.getState().openSettingsModal();
    expect(useUIStore.getState().isSettingsModalOpen).toBe(true);
    useUIStore.getState().closeSettingsModal();
    expect(useUIStore.getState().isSettingsModalOpen).toBe(false);
  });

  it('should toggle spotlight modal open and closed', () => {
    expect(useUIStore.getState().isSpotlightOpen).toBe(false);
    useUIStore.getState().openSpotlight();
    expect(useUIStore.getState().isSpotlightOpen).toBe(true);
    useUIStore.getState().toggleSpotlight();
    expect(useUIStore.getState().isSpotlightOpen).toBe(false);
    useUIStore.getState().toggleSpotlight();
    expect(useUIStore.getState().isSpotlightOpen).toBe(true);
    useUIStore.getState().closeSpotlight();
    expect(useUIStore.getState().isSpotlightOpen).toBe(false);
  });

  it('should manage areAnimationsEnabled state and toggle cleanly', () => {
    useUIStore.getState().setAreAnimationsEnabled(true);
    expect(useUIStore.getState().areAnimationsEnabled).toBe(true);

    useUIStore.getState().toggleAnimations();
    expect(useUIStore.getState().areAnimationsEnabled).toBe(false);

    useUIStore.getState().setAreAnimationsEnabled(true);
    expect(useUIStore.getState().areAnimationsEnabled).toBe(true);
  });
});
