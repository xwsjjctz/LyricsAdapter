/**
 * Compatibility re-exports for WebDAV range helpers.
 * General-purpose implementation lives in `./httpRange`.
 */
export {
  validateHttpRangeResponse as validateWebDAVRangeResponse,
  readArrayBufferWithLimit,
  type RangeValidationResult,
} from './httpRange';
