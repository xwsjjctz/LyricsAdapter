/** Shared visual only: the tile or list checkbox owns input and accessibility. */
export default function TrackSelectionMark({ selected }: { selected: boolean }) {
  return (
    <span className="track-selection-mark material-symbols-rounded" aria-hidden="true">
      {selected ? 'check_circle' : 'radio_button_unchecked'}
    </span>
  );
}
