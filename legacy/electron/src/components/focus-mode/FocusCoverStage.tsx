import React from 'react';
import { toCoverThumb } from '../../services/covers/coverUrl';

interface FocusCoverStageProps {
  coverUrl: string | undefined;
  isPlaying: boolean;
  scale?: number;
}

const FocusCoverStage: React.FC<FocusCoverStageProps> = ({ coverUrl, isPlaying, scale = 1 }) => (
  <div
    className="focus-cover-slot relative aspect-square w-[280px] lg:w-[340px] rounded-2xl"
    style={scale > 1 ? { width: `${340 * scale}px`, borderRadius: `${16 * scale}px` } : undefined}
  >
    <div className="focus-cover-stage absolute inset-0 shadow-[0_30px_80px_rgba(0,0,0,0.5)] rounded-[inherit] overflow-hidden group">
      <img
        src={toCoverThumb(coverUrl, 512 * scale)}
        className={`absolute inset-0 w-full h-full object-cover transition-transform duration-[6s] ${isPlaying ? 'scale-110' : 'scale-100'}`}
        alt="album cover"
      />
    </div>
  </div>
);

export default FocusCoverStage;
