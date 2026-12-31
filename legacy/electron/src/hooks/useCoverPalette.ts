import { useEffect, useMemo, useState } from 'react';
import { realCoverUrl, toCoverThumb } from '../services/covers/coverUrl';
import { getCoverPalette, type CoverPalette } from '../services/covers/coverPalette';

const PALETTE_THUMB_SIZE = 128;

export function useCoverPalette(coverUrl: string | undefined): CoverPalette | null {
  const url = useMemo(() => toCoverThumb(realCoverUrl(coverUrl), PALETTE_THUMB_SIZE), [coverUrl]);
  const [palette, setPalette] = useState<CoverPalette | null>(null);
  useEffect(() => {
    if (!url) {
      setPalette(null);
      return;
    }
    let cancelled = false;
    void getCoverPalette(url).then(colors => {
      if (!cancelled) setPalette(colors);
    });
    return () => { cancelled = true; };
  }, [url]);
  return palette;
}
