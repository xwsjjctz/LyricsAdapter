/** One entry of a context menu shown with the system menu API. */
export type NativeContextMenuItem =
  | { kind: 'action'; id: string; label: string }
  | { kind: 'header'; label: string }
  | { kind: 'separator' };

/** Collection names and counts are already localized by the switcher. */
export interface NativeCollectionMenuItem {
  id: string;
  name: string;
  detail: string;
  cover?: string | undefined;
}

export type NativeContextMenuRequest = {
  /** Window content coordinates (CSS px), usually the pointer position. */
  x: number;
  y: number;
} & (
  | { kind?: 'track'; items: NativeContextMenuItem[] }
  | { kind: 'collection'; activeId: string; items: NativeCollectionMenuItem[] }
);
