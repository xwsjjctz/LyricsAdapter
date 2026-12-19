/** Only presentation data crosses the bridge. The renderer owns the action. */
export interface ConfirmationRequest {
  title: string;
  message: string;
  confirmTitle: string;
  cancelTitle: string;
  destructive: boolean;
  /** Optional 128px PNG data URL, never a file path or remote address. */
  iconPng?: string;
}

/** A failed action leaves the confirmation open for retry. */
export interface ConfirmationState extends ConfirmationRequest {
  busy: boolean;
  error: string;
}
