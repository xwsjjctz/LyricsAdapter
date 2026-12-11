/**
 * IndexedDB Storage Service
 * Provides async, large-capacity storage for metadata and cover images
 * Replaces localStorage for better performance and larger storage quota
 * Includes data validation to prevent injection attacks
 */

import { openDB, deleteDB, DBSchema, IDBPDatabase } from 'idb';
import type { SyncedLyricLine } from '../../types';
import type { GDriveCachedMetadata, GDriveFileSnapshotEntry, GDriveSyncCursor } from '../gdrive/types';
import {
  validateMetadata,
  validateMetadataMap,
  validateSongId,
  type ValidatedMetadata
} from './dataValidator';
import { logger } from '../logger';
import { STORAGE } from '../../constants/config';
import type { LibraryData, LibraryIndexData } from './libraryStorage';

interface LyricsAdapterDB extends DBSchema {
  metadata: {
    key: string;
    value: {
      key: string;
      title: string;
      artist: string;
      album: string;
      duration: number;
      lyrics: string;
      syncedLyrics?: { time: number; text: string }[] | undefined;
      fileName: string;
      fileSize: number;
      lastModified: number;
    };
  };
  webdavMetadata: {
    key: string;
    value: {
      key: string;
      title: string;
      artist: string;
      album: string;
      coverUrl: string;
      duration: number;
      lyrics?: string;
      syncedLyrics?: { time: number; text: string }[] | undefined;
      fileSize: number;
      lastModified: string;
    };
  };
  library: {
    key: string;
    value: LibraryData | LibraryIndexData;
  };
  settings: {
    key: string;
    value: string;
  };
  webdavFileListSnapshot: {
    key: string;
    value: {
      key: string;
      size: number;
      lastModified: string;
    };
  };
  gdriveMetadata: {
    key: string;
    value: {
      key: string;
      title: string;
      artist: string;
      album: string;
      duration: number;
      coverUrl?: string | undefined;
      lyrics?: string | undefined;
      syncedLyrics?: SyncedLyricLine[] | undefined;
      size: number;
      modifiedTime: string;
      md5Checksum: string;
    };
  };
  gdriveFileListSnapshot: {
    key: string;
    value: {
      key: string;
      size: number;
      modifiedTime: string;
      md5Checksum: string;
      lrcFileId: string;
    };
  };
}

class IndexedDBStorageService {
  private db: IDBPDatabase<LyricsAdapterDB> | null = null;
  private initialized = false;
  /**
   * 一次会话内是否已尝试过 deleteDatabase 自愈。
   * 防止损坏反复时陷入"删了再开、开了又坏、再删"的循环。
   */
  private recoveryAttempted = false;

  /**
   * 判断错误是否属于"底层存储损坏"类，可通过删除数据库重建来自愈。
   * 典型表现：UnknownError: Internal error opening backing store for indexedDB.open
   */
  private isCorruptionError(error: unknown): boolean {
    if (!error) return false;
    const name = (error as { name?: string }).name;
    const msg = String((error as { message?: string }).message || error);
    if (name === 'UnknownError' || name === 'QuotaExceededError') return true;
    return /backing store|internal error|corrupt/i.test(msg);
  }

  /** 打开数据库（含升级迁移）。不包含自愈逻辑。 */
  private async openDatabase(): Promise<IDBPDatabase<LyricsAdapterDB>> {
    return openDB<LyricsAdapterDB>(STORAGE.DB_NAME, STORAGE.DB_VERSION, {
      upgrade(db, oldVersion, _newVersion, _transaction) {
        if (!db.objectStoreNames.contains('metadata')) {
          db.createObjectStore('metadata', { keyPath: 'key' });
          logger.debug('[IndexedDB] Created metadata store');
        }

        if (!db.objectStoreNames.contains('library')) {
          db.createObjectStore('library', { keyPath: 'key' });
          logger.debug('[IndexedDB] Created library store');
        }

        if (!db.objectStoreNames.contains('settings')) {
          db.createObjectStore('settings');
          logger.debug('[IndexedDB] Created settings store');
        }

        if (oldVersion < 2) {
          try {
            (db as unknown as { deleteObjectStore: (name: string) => void }).deleteObjectStore('covers');
            logger.debug('[IndexedDB] Removed covers store (v2 migration)');
          } catch {
            // Store may not exist, ignore
          }
        }

        if (oldVersion < 3) {
          if (!db.objectStoreNames.contains('webdavMetadata')) {
            db.createObjectStore('webdavMetadata', { keyPath: 'key' });
            logger.debug('[IndexedDB] Created webdavMetadata store');
          }
        }

        if (oldVersion < 4) {
          if (!db.objectStoreNames.contains('webdavFileListSnapshot')) {
            db.createObjectStore('webdavFileListSnapshot', { keyPath: 'key' });
            logger.debug('[IndexedDB] Created webdavFileListSnapshot store');
          }
        }

        if (oldVersion < 5) {
          if (!db.objectStoreNames.contains('gdriveMetadata')) {
            db.createObjectStore('gdriveMetadata', { keyPath: 'key' });
            logger.debug('[IndexedDB] Created gdriveMetadata store');
          }
          if (!db.objectStoreNames.contains('gdriveFileListSnapshot')) {
            db.createObjectStore('gdriveFileListSnapshot', { keyPath: 'key' });
            logger.debug('[IndexedDB] Created gdriveFileListSnapshot store');
          }
        }
      },
      blocked() {
        logger.warn('[IndexedDB] Database blocked by another tab');
      },
      blocking() {
        logger.warn('[IndexedDB] Database blocking another tab');
      },
      terminated: () => {
        logger.error('[IndexedDB] Database terminated unexpectedly');
        this.initialized = false;
      },
    });
  }

  /**
   * Initialize IndexedDB database.
   *
   * 若底层 LevelDB 损坏（"Internal error opening backing store"），
   * 自动 deleteDatabase 后重试一次。IndexedDB 内的全部数据按架构设计
   * 属于可重建缓存，删除不会影响纯用户数据（~/.la/state.sqlite3）。
   */
  async initialize(): Promise<void> {
    if (this.initialized) return;

    try {
      logger.debug('[IndexedDB] Opening database...');
      this.db = await this.openDatabase();
      this.initialized = true;
      logger.debug('[IndexedDB] ✓ Database ready');
      return;
    } catch (error) {
      logger.error('[IndexedDB] Failed to open database:', error);

      // 自愈：仅对底层损坏类错误尝试一次 deleteDatabase + 重开
      if (this.isCorruptionError(error) && !this.recoveryAttempted) {
        this.recoveryAttempted = true;
        logger.warn('[IndexedDB] Backing store appears corrupt — deleting and recreating database');
        try {
          await deleteDB(STORAGE.DB_NAME, {
            blocked() {
              logger.warn('[IndexedDB] deleteDatabase blocked (another connection held open)');
            },
          });
          this.db = await this.openDatabase();
          this.initialized = true;
          logger.info('[IndexedDB] ✓ Database recovered after recreation');
          return;
        } catch (recoveryError) {
          logger.error('[IndexedDB] Recovery failed:', recoveryError);
        }
      }

      // 自愈已尝试且仍失败：进入降级模式，避免后续每次调用都重试打开并抛错。
      // 各读写方法已有 `if (!this.db) return` 守卫，会安全返回空值，
      // 调用方据此回退到内存/文件来源。IndexedDB 仅是可重建缓存，不影响用户数据。
      this.initialized = true;
      this.db = null;
      logger.warn('[IndexedDB] Operating in degraded mode (cache disabled) for this session');
    }
  }

  private async ensureInitialized(): Promise<void> {
    if (!this.initialized) {
      await this.initialize();
    }
  }

  // ========== Metadata Operations ==========

  /**
   * Get metadata for a song
   * Returns validated metadata or null if invalid/not found
   */
  async getMetadata(songId: string): Promise<ValidatedMetadata | null> {
    await this.ensureInitialized();
    if (!this.db) return null;

    // Validate songId
    const validSongId = validateSongId(songId);
    if (!validSongId) {
      logger.warn(`[IndexedDB] Invalid songId: ${songId}`);
      return null;
    }

    try {
      const result = await this.db.get('metadata', validSongId);
      if (!result) {
        return null;
      }

      // Extract the metadata from the result (exclude the key field)
      const { key, ...metadata } = result;

      // Validate the metadata structure
      const validated = validateMetadata(metadata);
      if (!validated) {
        logger.warn(`[IndexedDB] Invalid metadata structure for ${validSongId}, removing from cache`);
        // Remove invalid entry
        await this.db.delete('metadata', validSongId);
        return null;
      }

      return validated;
    } catch (error) {
      logger.error(`[IndexedDB] Failed to get metadata for ${validSongId}:`, error);
      return null;
    }
  }

  /**
   * Set metadata for a song
   * Validates metadata before storing
   */
  async setMetadata(songId: string, metadata: any): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    // Validate songId
    const validSongId = validateSongId(songId);
    if (!validSongId) {
      logger.error(`[IndexedDB] Invalid songId: ${songId}`);
      throw new Error('Invalid songId');
    }

    // Validate metadata structure
    const validated = validateMetadata(metadata);
    if (!validated) {
      logger.error(`[IndexedDB] Invalid metadata structure for ${validSongId}`);
      throw new Error('Invalid metadata structure');
    }

    try {
      await this.db.put('metadata', { key: validSongId, ...validated });
      logger.debug(`[IndexedDB] ✓ Saved metadata for ${validSongId}`);
    } catch (error) {
      logger.error(`[IndexedDB] ✗ Failed to save metadata for ${validSongId}:`, error);
      throw error;
    }
  }

  /**
   * Delete metadata for a song
   * Validates songId before deletion
   */
  async deleteMetadata(songId: string): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    // Validate songId
    const validSongId = validateSongId(songId);
    if (!validSongId) {
      logger.warn(`[IndexedDB] Invalid songId for deletion: ${songId}`);
      return;
    }

    try {
      await this.db.delete('metadata', validSongId);
      logger.debug(`[IndexedDB] ✓ Deleted metadata for ${validSongId}`);
    } catch (error) {
      logger.error(`[IndexedDB] ✗ Failed to delete metadata for ${validSongId}:`, error);
    }
  }

  /**
   * Get all metadata
   * Returns validated metadata map, filtering out invalid entries
   */
  async getAllMetadata(): Promise<Record<string, ValidatedMetadata>> {
    await this.ensureInitialized();
    if (!this.db) {
      logger.error('[IndexedDB] Database not initialized!');
      return {};
    }

    try {
      const results = await this.db.getAll('metadata');
      const rawEntries: Record<string, any> = {};

      for (const result of results) {
        // Extract key and metadata from result
        const { key, ...metadata } = result;
        rawEntries[key] = metadata;
      }

      // Validate all entries
      const validatedEntries = validateMetadataMap(rawEntries);

      // If some entries were invalid, log a warning
      const filteredCount = Object.keys(rawEntries).length - Object.keys(validatedEntries).length;
      if (filteredCount > 0) {
        logger.warn(`[IndexedDB] Filtered out ${filteredCount} invalid metadata entries`);
      }

      logger.debug(`[IndexedDB] ✓ Loaded ${Object.keys(validatedEntries).length} valid metadata entries`);
      if (Object.keys(validatedEntries).length > 0) {
        logger.debug('[IndexedDB] Sample entries:', Object.keys(validatedEntries).slice(0, 3));
      }
      return validatedEntries;
    } catch (error) {
      logger.error('[IndexedDB] Failed to get all metadata:', error);
      return {};
    }
  }

  /**
   * Clear all metadata
   */
  async clearMetadata(): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    try {
      await this.db.clear('metadata');
      logger.debug('[IndexedDB] ✓ Cleared all metadata');
    } catch (error) {
      logger.error('[IndexedDB] Failed to clear metadata:', error);
    }
  }

  /**
   * 删除孤儿元数据：删除 metadata 表中不属于 activeTrackIds 的条目
   * @param activeTrackIds 当前库中所有活跃的 track ID 集合
   * @returns 被删除的条目数量
   */
  async deleteOrphanMetadata(activeTrackIds: Set<string>): Promise<number> {
    await this.ensureInitialized();
    if (!this.db) return 0;

    try {
      const allKeys = await this.db.getAllKeys('metadata');
      let deleted = 0;

      for (const key of allKeys) {
        if (!activeTrackIds.has(key as string)) {
          await this.db.delete('metadata', key);
          deleted++;
        }
      }

      if (deleted > 0) {
        logger.debug(`[IndexedDB] ✓ Deleted ${deleted} orphan metadata entries`);
      }
      return deleted;
    } catch (error) {
      logger.error('[IndexedDB] Failed to delete orphan metadata:', error);
      return 0;
    }
  }

  /**
   * 删除孤儿 WebDAV 元数据：删除 webdavMetadata 表中不属于 activeWebdavPaths 的条目
   */
  async deleteOrphanWebdavMetadata(activeWebdavPaths: Set<string>): Promise<number> {
    await this.ensureInitialized();
    if (!this.db) return 0;

    try {
      const allKeys = await this.db.getAllKeys('webdavMetadata');
      let deleted = 0;

      for (const key of allKeys) {
        if (!activeWebdavPaths.has(key as string)) {
          await this.db.delete('webdavMetadata', key);
          deleted++;
        }
      }

      if (deleted > 0) {
        logger.debug(`[IndexedDB] ✓ Deleted ${deleted} orphan WebDAV metadata entries`);
      }
      return deleted;
    } catch (error) {
      logger.error('[IndexedDB] Failed to delete orphan WebDAV metadata:', error);
      return 0;
    }
  }

  // ========== WebDAV Metadata Operations ==========

  async getWebdavMetadata(filePath: string): Promise<any | null> {
    await this.ensureInitialized();
    if (!this.db) return null;

    try {
      const result = await this.db.get('webdavMetadata', filePath);
      if (!result) return null;
      const { key, ...metadata } = result;
      return metadata;
    } catch (error) {
      logger.error(`[IndexedDB] Failed to get webdav metadata for ${filePath}:`, error);
      return null;
    }
  }

  async setWebdavMetadata(filePath: string, metadata: any): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    try {
      await this.db.put('webdavMetadata', { key: filePath, ...metadata });
    } catch (error) {
      logger.error(`[IndexedDB] Failed to save webdav metadata for ${filePath}:`, error);
    }
  }

  async getAllWebdavMetadata(): Promise<Record<string, any>> {
    await this.ensureInitialized();
    if (!this.db) return {};

    try {
      const results = await this.db.getAll('webdavMetadata');
      const entries: Record<string, any> = {};
      for (const result of results) {
        const { key, ...metadata } = result;
        entries[key] = metadata;
      }
      return entries;
    } catch (error) {
      logger.error('[IndexedDB] Failed to get all webdav metadata:', error);
      return {};
    }
  }

  async clearWebdavMetadata(): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    try {
      await this.db.clear('webdavMetadata');
      logger.debug('[IndexedDB] Cleared all webdav metadata');
    } catch (error) {
      logger.error('[IndexedDB] Failed to clear webdav metadata:', error);
    }
  }

  /**
   * 原子替换全部 webdavMetadata：清空 + 批量写入在同一个事务中完成。
   * 解决 saveMetadataCache 先 clear 再逐条 set 的竞态问题——
   * 中途崩溃不会导致 IndexedDB 中的元数据只剩半份。
   */
  async replaceAllWebdavMetadata(entries: Record<string, any>): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    try {
      const tx = this.db.transaction('webdavMetadata', 'readwrite');
      const store = tx.objectStore('webdavMetadata');
      await store.clear();
      for (const [key, value] of Object.entries(entries)) {
        await store.put({ key, ...value });
      }
      await tx.done;
      logger.debug(`[IndexedDB] ✓ Atomically replaced webdav metadata (${Object.keys(entries).length} entries)`);
    } catch (error) {
      logger.error('[IndexedDB] Failed to atomically replace webdav metadata:', error);
      throw error; // 让调用方感知失败
    }
  }

  // ========== WebDAV File List Snapshot Operations ==========

  async getFileListSnapshot(): Promise<Record<string, { size: number; lastModified: string }> | null> {
    await this.ensureInitialized();
    if (!this.db) return null;

    try {
      const results = await this.db.getAll('webdavFileListSnapshot');
      if (results.length === 0) return null;
      const entries: Record<string, { size: number; lastModified: string }> = {};
      for (const result of results) {
        const { key, ...data } = result;
        entries[key] = data;
      }
      return entries;
    } catch (error) {
      logger.error('[IndexedDB] Failed to get file list snapshot:', error);
      return null;
    }
  }

  async setFileListSnapshot(snapshot: Record<string, { size: number; lastModified: string }>): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    try {
      const tx = this.db.transaction('webdavFileListSnapshot', 'readwrite');
      await tx.store.clear();
      for (const [key, data] of Object.entries(snapshot)) {
        await tx.store.put({ key, ...data });
      }
      await tx.done;
      logger.debug('[IndexedDB] ✓ Saved file list snapshot (' + Object.keys(snapshot).length + ' files)');
    } catch (error) {
      logger.error('[IndexedDB] Failed to save file list snapshot:', error);
    }
  }

  async clearFileListSnapshot(): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    try {
      await this.db.clear('webdavFileListSnapshot');
      logger.debug('[IndexedDB] Cleared file list snapshot');
    } catch (error) {
      logger.error('[IndexedDB] Failed to clear file list snapshot:', error);
    }
  }

  // ========== Google Drive Metadata Operations ==========
  // Keyed by Drive file id; mirrors the WebDAV stores so a Drive library is
  // cached the same way but never shares keys with WebDAV paths.

  async getGDriveMetadata(fileId: string): Promise<GDriveCachedMetadata | null> {
    await this.ensureInitialized();
    if (!this.db) return null;

    try {
      const result = await this.db.get('gdriveMetadata', fileId);
      if (!result) return null;
      const { key: _key, ...metadata } = result;
      return metadata as GDriveCachedMetadata;
    } catch (error) {
      logger.error(`[IndexedDB] Failed to get Google Drive metadata for ${fileId}:`, error);
      return null;
    }
  }

  async getAllGDriveMetadata(): Promise<Record<string, GDriveCachedMetadata>> {
    await this.ensureInitialized();
    if (!this.db) return {};

    try {
      const results = await this.db.getAll('gdriveMetadata');
      const entries: Record<string, GDriveCachedMetadata> = {};
      for (const result of results) {
        const { key, ...metadata } = result;
        entries[key] = metadata as GDriveCachedMetadata;
      }
      return entries;
    } catch (error) {
      logger.error('[IndexedDB] Failed to get all Google Drive metadata:', error);
      return {};
    }
  }

  /** Incrementally upserts a batch of Google Drive metadata entries without clearing existing rows. */
  async putGDriveMetadataBatch(entries: Record<string, GDriveCachedMetadata>): Promise<void> {
    const items = Object.entries(entries);
    if (items.length === 0) return;
    await this.ensureInitialized();
    if (!this.db) return;

    try {
      const tx = this.db.transaction('gdriveMetadata', 'readwrite');
      const store = tx.objectStore('gdriveMetadata');
      for (const [key, value] of items) {
        await store.put({ key, ...value });
      }
      await tx.done;
      logger.debug(`[IndexedDB] ✓ Incrementally saved Google Drive metadata (${items.length} entries)`);
    } catch (error) {
      logger.error('[IndexedDB] Failed to incrementally save Google Drive metadata:', error);
      throw error;
    }
  }

  /** Atomic replace so a crash mid-save cannot leave half a metadata table. */
  async replaceAllGDriveMetadata(entries: Record<string, GDriveCachedMetadata>): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    try {
      const tx = this.db.transaction('gdriveMetadata', 'readwrite');
      const store = tx.objectStore('gdriveMetadata');
      await store.clear();
      for (const [key, value] of Object.entries(entries)) {
        await store.put({ key, ...value });
      }
      await tx.done;
      logger.debug(`[IndexedDB] ✓ Atomically replaced Google Drive metadata (${Object.keys(entries).length} entries)`);
    } catch (error) {
      logger.error('[IndexedDB] Failed to atomically replace Google Drive metadata:', error);
      throw error;
    }
  }

  async clearGDriveMetadata(): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    try {
      await this.db.clear('gdriveMetadata');
      logger.debug('[IndexedDB] Cleared Google Drive metadata');
    } catch (error) {
      logger.error('[IndexedDB] Failed to clear Google Drive metadata:', error);
    }
  }

  // ========== Google Drive File List Snapshot Operations ==========

  async getGDriveFileListSnapshot(): Promise<Record<string, GDriveFileSnapshotEntry> | null> {
    await this.ensureInitialized();
    if (!this.db) return null;

    try {
      const results = await this.db.getAll('gdriveFileListSnapshot');
      if (results.length === 0) return null;
      const entries: Record<string, GDriveFileSnapshotEntry> = {};
      for (const result of results) {
        const { key, ...data } = result;
        entries[key] = data;
      }
      return entries;
    } catch (error) {
      logger.error('[IndexedDB] Failed to get Google Drive file list snapshot:', error);
      return null;
    }
  }

  async setGDriveFileListSnapshot(snapshot: Record<string, GDriveFileSnapshotEntry>): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    try {
      const tx = this.db.transaction('gdriveFileListSnapshot', 'readwrite');
      await tx.store.clear();
      for (const [key, data] of Object.entries(snapshot)) {
        await tx.store.put({ key, ...data });
      }
      await tx.done;
      logger.debug('[IndexedDB] ✓ Saved Google Drive file list snapshot (' + Object.keys(snapshot).length + ' files)');
    } catch (error) {
      logger.error('[IndexedDB] Failed to save Google Drive file list snapshot:', error);
    }
  }

  async clearGDriveFileListSnapshot(): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    try {
      await this.db.clear('gdriveFileListSnapshot');
      logger.debug('[IndexedDB] Cleared Google Drive file list snapshot');
    } catch (error) {
      logger.error('[IndexedDB] Failed to clear Google Drive file list snapshot:', error);
    }
  }

  // ========== Google Drive Changes Cursor Operations ==========

  private static readonly GDRIVE_SYNC_CURSOR_KEY = 'gdrive-sync-cursor';

  async getGDriveSyncCursor(): Promise<GDriveSyncCursor | null> {
    const raw = await this.getSetting(IndexedDBStorageService.GDRIVE_SYNC_CURSOR_KEY);
    if (!raw) return null;
    try {
      const parsed = JSON.parse(raw) as Partial<GDriveSyncCursor>;
      if (
        !parsed
        || typeof parsed.folderId !== 'string'
        || !parsed.folderId
        || typeof parsed.pageToken !== 'string'
        || !parsed.pageToken
        || !Array.isArray(parsed.visitedFolderIds)
        || typeof parsed.hasShortcuts !== 'boolean'
        || !Array.isArray(parsed.files)
      ) {
        return null;
      }
      // Cursors stored before the account binding existed have no `accountEmail`;
      // they read back as empty so the fast path rejects them and rescans.
      return {
        folderId: parsed.folderId,
        accountEmail: typeof parsed.accountEmail === 'string'
          ? parsed.accountEmail.trim().toLowerCase()
          : '',
        pageToken: parsed.pageToken,
        visitedFolderIds: parsed.visitedFolderIds,
        hasShortcuts: parsed.hasShortcuts,
        files: parsed.files,
      };
    } catch (error) {
      logger.warn('[IndexedDB] Failed to parse Google Drive sync cursor:', error);
      return null;
    }
  }

  async setGDriveSyncCursor(cursor: GDriveSyncCursor): Promise<void> {
    await this.setSetting(IndexedDBStorageService.GDRIVE_SYNC_CURSOR_KEY, JSON.stringify(cursor));
  }

  async clearGDriveSyncCursor(): Promise<void> {
    await this.deleteSetting(IndexedDBStorageService.GDRIVE_SYNC_CURSOR_KEY);
  }

  // ========== Library Operations ==========

  /**
   * Browser-mode library index. Desktop keeps it on disk through the main
   * process; libraryStorage picks the backend, so callers never branch.
   */
  async saveLibrary(library: LibraryData | LibraryIndexData): Promise<boolean> {
    await this.ensureInitialized();
    if (!this.db) return false;

    try {
      // Store with key for retrieval - use unknown to avoid type conflicts
      const libraryEntry = { ...library, key: 'main' } as unknown as LibraryData | LibraryIndexData;
      await this.db.put('library', libraryEntry);
      logger.debug('[IndexedDB] ✓ Saved library to IndexedDB');
      return true;
    } catch (error) {
      logger.error('[IndexedDB] Failed to save library:', error);
      return false;
    }
  }

  async loadLibrary(): Promise<LibraryIndexData | null> {
    await this.ensureInitialized();
    if (!this.db) return null;

    try {
      const entry = await this.db.get('library', 'main') as (LibraryIndexData & { key?: string }) | undefined;
      if (!entry) return null;
      const { key: _key, ...library } = entry;
      return library as LibraryIndexData;
    } catch (error) {
      logger.error('[IndexedDB] Failed to load library:', error);
      return null;
    }
  }

  // ========== Settings Operations ==========

  /**
   * Get a setting value by key
   */
  async getSetting(key: string): Promise<string | null> {
    await this.ensureInitialized();
    if (!this.db) return null;

    try {
      const result = await this.db.get('settings', key);
      return result ?? null;
    } catch (error) {
      logger.error(`[IndexedDB] Failed to get setting ${key}:`, error);
      return null;
    }
  }

  /**
   * Set a setting value
   */
  async setSetting(key: string, value: string): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    try {
      await this.db.put('settings', value, key);
      logger.debug(`[IndexedDB] ✓ Saved setting: ${key}`);
    } catch (error) {
      logger.error(`[IndexedDB] Failed to save setting ${key}:`, error);
    }
  }

  /**
   * Delete a setting
   */
  async deleteSetting(key: string): Promise<void> {
    await this.ensureInitialized();
    if (!this.db) return;

    try {
      await this.db.delete('settings', key);
      logger.debug(`[IndexedDB] ✓ Deleted setting: ${key}`);
    } catch (error) {
      logger.error(`[IndexedDB] Failed to delete setting ${key}:`, error);
    }
  }

  /**
   * Close database connection
   */
  async close(): Promise<void> {
    if (this.db) {
      this.db.close();
      this.db = null;
      this.initialized = false;
      logger.debug('[IndexedDB] Database closed');
    }
  }
}

// Export singleton instance
export const indexedDBStorage = new IndexedDBStorageService();
