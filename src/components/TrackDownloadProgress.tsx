import { useTranslation } from 'react-i18next';
import type { OnlineProgressEntry } from '../types/onlineProgress';

/** The track stays clickable; the ring only reports real transfer progress. */
export default function TrackDownloadProgress({ entry, title }: { entry: OnlineProgressEntry; title: string }) {
  const { t } = useTranslation();
  const percent = Number.isFinite(entry.percent) ? Math.max(0, Math.min(100, Math.round(entry.percent))) : 0;
  const phase = entry.phase ?? 'downloading';
  return (
    <svg className="track-download" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="2.4"
      role="progressbar" aria-label={`${title}：${t(`wall.download.${phase}`)}`}
      aria-valuenow={phase === 'downloading' ? percent : undefined}>
      <circle cx="12" cy="12" r="10" opacity="0.24" />
      <circle className="track-download__fill" cx="12" cy="12" r="10" transform="rotate(-90 12 12)"
        pathLength="100" strokeDasharray="100" strokeDashoffset={100 - percent}
        strokeLinecap={percent === 0 ? 'butt' : 'round'} />
    </svg>
  );
}
