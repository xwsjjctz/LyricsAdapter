import { useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { getDesktopAPI } from '../../../services/desktopAdapter';
import { settingsManager } from '../../../services/storage/settingsManager';
import { Switch } from '../../ui';
import { useSettingValue } from '../../../hooks/useSettingValue';
import type { SettingsTheme } from '../shared';

const BG_OPACITY_PERSIST_DELAY_MS = 500;

const readBgBlurTrans = () => settingsManager.getBgBlurTrans();
const readBlurRadius = () => settingsManager.getFocusBgBlurRadius();
const readGlassExpansion = () => settingsManager.getFocusGlassExpansion();
const readAmllBackground = () => settingsManager.getFocusAmllBackgroundEnabled();
const readFontSize = () => settingsManager.getFocusLyricsFontSize();
const readLineSpacing = () => settingsManager.getFocusLyricLineSpacing();
const readEnhancedFont = () => settingsManager.getFocusEnhancedFontEnabled();

interface RangeRowProps {
  theme: SettingsTheme;
  label: string;
  value: number;
  min: number;
  max: number;
  step: number;
  display: string;
  onChange: (value: number) => void;
}

function RangeRow({ theme, label, value, min, max, step, display, onChange }: RangeRowProps) {
  return (
    <div className="settings-row border-[var(--theme-border-light)]">
      <span className="settings-row__label text-[var(--theme-text-secondary)]">{label}</span>
      <div className="flex items-center gap-2">
        <span className="text-xs tabular-nums w-10 text-right text-[var(--theme-text-muted)]">{display}</span>
        <input
          type="range"
          aria-label={label}
          min={min}
          max={max}
          step={step}
          value={value}
          onChange={event => onChange(Number(event.target.value))}
          className={theme.rangeClassName}
          style={theme.rangeStyle(((value - min) / (max - min)) * 100)}
        />
      </div>
    </div>
  );
}

/** Previews the backdrop opacity on Focus Mode while the slider moves. */
function previewBackdropOpacity(value: number): void {
  const preview = (window as unknown as { bg_blur_trans?: (value: number) => void }).bg_blur_trans;
  if (typeof preview === 'function') preview(value);
}

/** Focus Mode settings shared by the web and native sheets; the opacity persists once it settles. */
export function useFocusModeSettings() {
  const storedOpacity = useSettingValue(readBgBlurTrans);
  const blurRadius = useSettingValue(readBlurRadius);
  const glassExpansion = useSettingValue(readGlassExpansion);
  const amllBackground = useSettingValue(readAmllBackground);
  const fontSize = useSettingValue(readFontSize);
  const lineSpacing = useSettingValue(readLineSpacing);
  const enhancedFont = useSettingValue(readEnhancedFont);
  const isWindows = getDesktopAPI()?.platform === 'win32';

  // Opacity previews live while dragging and persists once the slider settles.
  const [opacity, setOpacity] = useState(storedOpacity);
  useEffect(() => setOpacity(storedOpacity), [storedOpacity]);
  useEffect(() => {
    if (opacity === storedOpacity) return;
    const timer = setTimeout(() => { void settingsManager.setBgBlurTrans(opacity); }, BG_OPACITY_PERSIST_DELAY_MS);
    return () => clearTimeout(timer);
  }, [opacity, storedOpacity]);
  const changeOpacity = (value: number) => {
    setOpacity(value);
    previewBackdropOpacity(value);
  };

  return { opacity, changeOpacity, blurRadius, glassExpansion, amllBackground, fontSize, lineSpacing, enhancedFont, isWindows };
}

/** Focus mode appearance: backdrop and scrolling lyrics. Shown under Experimental features. */
export default function FocusModeSection({ theme }: { theme: SettingsTheme }) {
  const { t } = useTranslation();
  const { opacity, changeOpacity, blurRadius, glassExpansion, amllBackground, fontSize, lineSpacing, enhancedFont, isWindows } = useFocusModeSettings();

  return (
    <section className="space-y-2" aria-labelledby="focus-mode-settings-title">
      {/* The section is "Experimental features", so the card says what it configures. */}
      <h3 id="focus-mode-settings-title" className="px-1 text-sm font-medium text-[var(--theme-text-primary)]">{t('settings.nav.focus')}</h3>
      <div className="settings-card r-card border bg-[var(--theme-background-card)] border-[var(--theme-border-light)]">
        <div className="settings-row border-[var(--theme-border-light)]">
          <div className="min-w-0">
            <div className="settings-row__label text-[var(--theme-text-secondary)]">{t('settings.focusGlassExpansion')}</div>
            <p id="focus-expansion-help" className="text-xs text-[var(--theme-text-muted)]">{t('settings.focusGlassExpansionDesc')}</p>
          </div>
          <Switch checked={glassExpansion} label={t('settings.focusGlassExpansion')} describedBy="focus-expansion-help"
            onChange={enabled => { void settingsManager.setFocusGlassExpansion(enabled); }} />
        </div>
        <div className="settings-row border-[var(--theme-border-light)]">
          <div className="min-w-0">
            <div className="settings-row__label text-[var(--theme-text-secondary)]">{t('settings.focusAmllBackground')}</div>
          </div>
          <Switch checked={amllBackground} label={t('settings.focusAmllBackground')}
            onChange={enabled => { void settingsManager.setFocusAmllBackgroundEnabled(enabled); }} />
        </div>
        <RangeRow theme={theme} label={t('settings.bgBlurTrans')} value={opacity} min={0} max={1} step={0.01}
          display={opacity.toFixed(2)}
          onChange={changeOpacity} />
        {/* The mesh gradient has no blur radius; it only applies to the classic cover. */}
        {!amllBackground && (
          <RangeRow theme={theme} label={t('settings.focusBgBlurRadius')} value={blurRadius} min={40} max={80} step={1}
            display={`${blurRadius}px`} onChange={value => { void settingsManager.setFocusBgBlurRadius(value); }} />
        )}
        <RangeRow theme={theme} label={t('settings.focusLyricsFontSize')} value={fontSize} min={24} max={40} step={1}
          display={`${fontSize}px`} onChange={value => { void settingsManager.setFocusLyricsFontSize(value); }} />
        <RangeRow theme={theme} label={t('settings.focusLyricLineSpacing')} value={lineSpacing} min={12} max={48} step={1}
          display={`${lineSpacing}px`} onChange={value => { void settingsManager.setFocusLyricLineSpacing(value); }} />
        {isWindows && (
          <div className="settings-row border-[var(--theme-border-light)]">
            <div className="min-w-0">
              <div className="settings-row__label text-[var(--theme-text-secondary)]">{t('settings.focusEnhancedFontEnabled')}</div>
            </div>
            <Switch checked={enhancedFont} label={t('settings.focusEnhancedFontEnabled')}
              onChange={enabled => { void settingsManager.setFocusEnhancedFontEnabled(enabled); }} />
          </div>
        )}
      </div>
    </section>
  );
}
