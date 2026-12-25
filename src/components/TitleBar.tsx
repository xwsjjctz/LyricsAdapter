import React, { memo, useState, useEffect, useId } from 'react';
import { useWindowControls } from '../hooks/useWindowControls';
import { nativePaletteOwnsKeyboard } from '../hooks/useNativePalette';
import { nativeSettingsOwnsKeyboard } from '../services/nativeSettingsFocus';
import { getDesktopAPI } from '../services/desktopAdapter';
import { useTranslation } from 'react-i18next';
import { getMacTitleBarLayout } from '../shared/macTitleBarLayout';
import { useWindowsChromeAppearance } from '../hooks/useWindowsChromeAppearance';

// 窗口控制按钮图标组件
const MinimizeIcon = () => (
  <svg width="12" height="12" viewBox="0 0 12 12" fill="currentColor">
    <rect x="1" y="5.5" width="10" height="1" rx="0.5" />
  </svg>
);

const MaximizeIcon = () => (
  <svg width="12" height="12" viewBox="0 0 12 12" fill="none" stroke="currentColor" strokeWidth="1.2">
    <rect x="1.5" y="1.5" width="9" height="9" rx="1" />
  </svg>
);

const RestoreIcon = () => (
  <svg width="12" height="12" viewBox="0 0 12 12" fill="none" stroke="currentColor" strokeWidth="1.2">
    <rect x="2.5" y="4.5" width="7" height="6" rx="1" />
    <path d="M4 4.5V3.5C4 2.94772 4.44772 2.5 5 2.5H9C9.55228 2.5 10 2.94772 10 3.5V7.5" />
  </svg>
);

const CloseIcon = () => (
  <svg width="12" height="12" viewBox="0 0 12 12" fill="none" stroke="currentColor" strokeWidth="1.2">
    <path d="M2.5 2.5L9.5 9.5M9.5 2.5L2.5 9.5" strokeLinecap="round" />
  </svg>
);

const CollapseIcon = () => (
  <svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor">
    <path d="M7.41 8.59L12 13.17l4.59-4.58L18 10l-6 6-6-6 1.41-1.41z" />
  </svg>
);

// Matches SwiftUI's FocusLight for macOS 27 traffic lights: translucent fill
// plus polar top/bottom specular arcs that fade to zero along the left and
// right sides. Only the icon rotates so the lighting stays anchored to the dot.
const GLOSSY_INNER_RIM_STOPS: ReadonlyArray<readonly [string, number]> = [
  ['0%', 0.43],
  ['7%', 0.20],
  ['15%', 0.07],
  ['25%', 0],
  ['75%', 0],
  ['85%', 0.06],
  ['93%', 0.18],
  ['100%', 0.39],
];

const GLOSSY_OUTER_RIM_STOPS: ReadonlyArray<readonly [string, number]> = [
  ['0%', 0.90],
  ['7%', 0.44],
  ['15%', 0.16],
  ['26%', 0.05],
  ['36%', 0],
  ['64%', 0],
  ['74%', 0.04],
  ['85%', 0.13],
  ['93%', 0.39],
  ['100%', 0.84],
];

const GLOSSY_ACTIVE_FILL_STOPS: ReadonlyArray<readonly [string, string, number?]> = [
  ['0%', '#5d98f8'],
  ['32%', '#3b82f6'],
  ['48%', '#3b82f6'],
  ['64%', '#5a95f6'],
  ['100%', '#6299f5'],
];

const GLOSSY_INACTIVE_DARK_FILL_STOPS: ReadonlyArray<readonly [string, string, number?]> = [
  ['30%', '#ffffff', 0.182],
  ['72%', '#ffffff', 0.140],
];

const GLOSSY_INACTIVE_LIGHT_FILL_STOPS: ReadonlyArray<readonly [string, string, number?]> = [
  ['30%', '#000000', 0.125],
  ['72%', '#000000', 0.100],
];

function useSystemDarkMode(enabled: boolean): boolean {
  const [isDark, setIsDark] = useState(() => {
    if (typeof window === 'undefined' || typeof window.matchMedia !== 'function') return true;
    return window.matchMedia('(prefers-color-scheme: dark)').matches;
  });

  useEffect(() => {
    if (!enabled || typeof window === 'undefined' || typeof window.matchMedia !== 'function') return;
    const media = window.matchMedia('(prefers-color-scheme: dark)');
    setIsDark(media.matches);
    const onChange = (event: MediaQueryListEvent) => setIsDark(event.matches);
    media.addEventListener('change', onChange);
    return () => media.removeEventListener('change', onChange);
  }, [enabled]);

  return isDark;
}

interface MacFocusLightProps {
  size: number;
  active: boolean;
  dark: boolean;
  glossy: boolean;
}

const MacFocusLight: React.FC<MacFocusLightProps> = memo(({ size, active, dark, glossy }) => {
  const uid = useId().replace(/:/g, '');
  if (!glossy) {
    return (
      <span
        aria-hidden="true"
        className="absolute inset-0 rounded-full pointer-events-none"
        style={{
          backgroundColor: active
            ? '#3b82f6'
            : dark ? 'rgba(255, 255, 255, 0.15)' : 'rgba(0, 0, 0, 0.12)',
        }}
      />
    );
  }

  const r = size / 2;
  const clipId = `${uid}-clip`;
  const fillId = `${uid}-fill`;
  const innerRimId = `${uid}-inner`;
  const outerRimId = `${uid}-outer`;
  const fillStops = active
    ? GLOSSY_ACTIVE_FILL_STOPS
    : dark ? GLOSSY_INACTIVE_DARK_FILL_STOPS : GLOSSY_INACTIVE_LIGHT_FILL_STOPS;
  const rimColor = active
    ? 'rgb(196, 222, 255)'
    : dark ? 'rgb(186, 184, 184)' : '#ffffff';

  return (
    <svg
      aria-hidden="true"
      width={size}
      height={size}
      viewBox={`0 0 ${size} ${size}`}
      className="absolute inset-0 pointer-events-none"
    >
      <defs>
        <clipPath id={clipId}>
          <circle cx={r} cy={r} r={r} />
        </clipPath>
        <linearGradient id={fillId} x1="0" y1="0" x2="0" y2={size} gradientUnits="userSpaceOnUse">
          {fillStops.map(([offset, color, opacity]) => (
            <stop key={offset} offset={offset} stopColor={color} stopOpacity={opacity ?? 1} />
          ))}
        </linearGradient>
        <linearGradient id={innerRimId} x1="0" y1="0" x2="0" y2={size} gradientUnits="userSpaceOnUse">
          {GLOSSY_INNER_RIM_STOPS.map(([offset, opacity]) => (
            <stop key={offset} offset={offset} stopColor={rimColor} stopOpacity={opacity} />
          ))}
        </linearGradient>
        <linearGradient id={outerRimId} x1="0" y1="0" x2="0" y2={size} gradientUnits="userSpaceOnUse">
          {GLOSSY_OUTER_RIM_STOPS.map(([offset, opacity]) => (
            <stop key={offset} offset={offset} stopColor={rimColor} stopOpacity={opacity} />
          ))}
        </linearGradient>
      </defs>
      <g clipPath={`url(#${clipId})`}>
        <rect width={size} height={size} fill={`url(#${fillId})`} />
        <circle cx={r} cy={r} r={r - 0.5} fill="none" stroke={`url(#${innerRimId})`} strokeWidth={1} />
        <circle cx={r} cy={r} r={r - 0.25} fill="none" stroke={`url(#${outerRimId})`} strokeWidth={0.5} />
      </g>
    </svg>
  );
});

MacFocusLight.displayName = 'MacFocusLight';

interface TitleBarProps {
  isFocusMode?: boolean;
  onToggleFocusMode?: () => void;
}

const TitleBar: React.FC<TitleBarProps> = memo(({ isFocusMode, onToggleFocusMode }) => {
  const { canControl, minimize, maximize, close, isMaximized, isFullScreen } = useWindowControls();

  const { t } = useTranslation();

  // Window focus state (for focus button styling)
  const [isWindowFocused, setIsWindowFocused] = useState(true);
  useEffect(() => {
    const handleFocus = () => setIsWindowFocused(true);
    const handleBlur = () => { if (!nativePaletteOwnsKeyboard() && !nativeSettingsOwnsKeyboard()) setIsWindowFocused(false); };
    window.addEventListener('focus', handleFocus);
    window.addEventListener('blur', handleBlur);
    return () => {
      window.removeEventListener('focus', handleFocus);
      window.removeEventListener('blur', handleBlur);
    };
  }, []);

  // 检测平台
  const desktopAPI = getDesktopAPI();
  const platform = desktopAPI?.platform || '';
  const isMacOS = platform === 'darwin';
  const isWindows = platform === 'win32';
  const isLinux = platform === 'linux';
  const isSystemDark = useSystemDarkMode(isMacOS);
  useWindowsChromeAppearance(isWindows, !!isFocusMode);

  // 如果不在桌面环境，不显示标题栏
  if (!canControl) {
    return null;
  }

  if (isMacOS) {
    const layout = getMacTitleBarLayout(desktopAPI?.osRelease);
    return (
      <div
        className="fixed top-0 left-0 right-0 bg-transparent select-none z-[160] flex items-start"
        style={{
          height: layout.height,
          WebkitAppRegion: 'drag',
          WebkitUserSelect: 'none',
          userSelect: 'none'
        } as React.CSSProperties}
      >
        <div className="h-full shrink-0" style={{ width: layout.dotLeft - 5 }} />
        <div className="h-full flex items-center" style={{ WebkitAppRegion: 'no-drag', visibility: isFullScreen ? 'hidden' : 'visible' } as React.CSSProperties}>
          <button
            onClick={onToggleFocusMode}
            data-no-gsap-bounce
            className="titlebar-focus-dot h-full flex items-center justify-center pl-[5px] pr-0.5"
            aria-label={isFocusMode ? t('titleBar.exitFocusMode') : t('titleBar.enterFocusMode')}
          >
            <div
              className="titlebar-focus-dot__light relative rounded-full flex items-center justify-center"
              style={{
                width: layout.dotSize,
                height: layout.dotSize,
              }}
            >
              <MacFocusLight
                size={layout.dotSize}
                active={isWindowFocused}
                dark={isSystemDark}
                glossy={layout.glossy}
              />
              {isWindowFocused && (
                <span
                  className="titlebar-focus-dot__glyph relative z-[1] material-symbols-rounded"
                  style={{
                    color: layout.glossy ? 'rgba(0, 32, 96, 0.75)' : 'black',
                    fontSize: 12,
                    transform: isFocusMode ? 'rotate(0deg)' : 'rotate(180deg)',
                    transition: 'transform 0.25s cubic-bezier(0.4, 0, 0.2, 1)',
                  }}
                >
                  expand_more
                </span>
              )}
            </div>
          </button>
        </div>
        <div className="flex-1" />
      </div>
    );
  }

  // Windows 的最小化/最大化/关闭由系统绘制（Window Controls Overlay），保留贴靠布局；
  // 这里只铺拖动区域，并把专注模式按钮放在系统按钮左侧。
  if (isWindows) {
    return (
      <div
        className="windows-titlebar fixed top-0 select-none z-[160] flex items-stretch"
        style={{
          WebkitAppRegion: 'drag',
          WebkitUserSelect: 'none',
          userSelect: 'none'
        } as React.CSSProperties}
      >
        <div className="flex-1" />
        <button
          onClick={onToggleFocusMode}
          data-no-gsap-bounce
          className="titlebar-btn"
          style={{ WebkitAppRegion: 'no-drag' } as React.CSSProperties}
          aria-label={isFocusMode ? t('titleBar.exitFocusMode') : t('titleBar.enterFocusMode')}
        >
          <span style={{ display: 'flex', transform: isFocusMode ? 'rotate(0deg)' : 'rotate(180deg)', transition: 'transform 0.25s cubic-bezier(0.4, 0, 0.2, 1)' }}>
            <CollapseIcon />
          </span>
        </button>
      </div>
    );
  }

  // Linux 渲染自定义标题栏和窗口控制按钮
  return (
      <div
        className={`fixed top-0 left-0 right-0 h-9 bg-transparent select-none z-[160] flex items-start${isLinux ? ' rounded-lg overflow-hidden' : ''}`}
        style={{
          WebkitAppRegion: 'drag',
          WebkitUserSelect: 'none',
          userSelect: 'none'
        } as React.CSSProperties}
      >
        {/* 左侧拖动空间 */}
        <div className="flex-1 h-full" />

        {/* 右侧窗口控制按钮 */}
        <div
          className="flex items-center h-full ml-auto"
          style={{ WebkitAppRegion: 'no-drag' } as React.CSSProperties}
        >
          <button
            onClick={onToggleFocusMode}
            data-no-gsap-bounce
            className="titlebar-btn"
            aria-label={isFocusMode ? t('titleBar.exitFocusMode') : t('titleBar.enterFocusMode')}
          >
            <span className="transition-transform duration-250 ease-out" style={{ transform: isFocusMode ? 'rotate(0deg)' : 'rotate(180deg)', transition: 'transform 0.25s cubic-bezier(0.4, 0, 0.2, 1)' }}>
              <CollapseIcon />
            </span>
          </button>
          <button
            onClick={minimize}
            data-no-gsap-bounce
            className="titlebar-btn"
            aria-label={t('titleBar.minimize')}
          >
            <MinimizeIcon />
          </button>
          <button
            onClick={maximize}
            data-no-gsap-bounce
            className="titlebar-btn"
            aria-label={isMaximized ? t('titleBar.restore') : t('titleBar.maximize')}
          >
            {isMaximized ? <RestoreIcon /> : <MaximizeIcon />}
          </button>
          <button
            onClick={close}
            data-no-gsap-bounce
            className="titlebar-btn titlebar-btn--close"
            aria-label={t('titleBar.close')}
          >
            <CloseIcon />
          </button>
        </div>
      </div>
    );
});

TitleBar.displayName = 'TitleBar';

export default TitleBar;
