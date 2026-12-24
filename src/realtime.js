/**
 * Real-time subscriptions for live inventory updates.
 *
 * Each subscription lives for the duration of the view that created it.
 * The view must call cleanup() when it unmounts to avoid leaks.
 *
 * Subscriptions are scoped to the user's RLS policy, so they automatically
 * respect who can see what (rep: own outlet, leader: outlet, supervisor:
 * zone, admin: everything).
 *
 * Usage in a view:
 *   const { channel, subscribe, cleanup } = useRealtime({
 *     onStockUnits: (rows) => { ... },
 *     onScans: (rows) => { ... },
 *     onCardRequests: (rows) => { ... },
 *     onStockMovements: (rows) => { ... },
 *   });
 *   // ... render UI ...
 *   cleanup(); // unsubscribe when done
 */
import { supabase } from './supabase.js';
export { getCached, setCached, invalidateCache };

export function useRealtime({
  onStockUnits,
  onScans,
  onCardRequests,
  onStockMovements,
} = {}) {
  const channels = new Map(); // value -> channelRef

  /**
   * Subscribe to a table and call the callback with new rows.
   * The callback receives only the columns we need, not 'select(*)'.
   */
  function subscribeTable(table, callback, filter = '') {
    // Avoid duplicate subscriptions
    if (channels.has(table)) {
      // already subscribed
      return channels.get(table);
    }

    const client = supabase();
    const channel = client.channel(`icc_${table}`);

    // Build the filter: default to the user's RLS scope.
    // If a custom filter was provided, append it.
    const filterString = filter ? `?filter=${filter}` : '';

    // Subscribe to INSERT and UPDATE events (INSERT catches new rows,
    // UPDATE catches status/field changes)
    channel
      .on(
        'postgres_changes',
        {
          event: 'INSERT',
          schema: 'public',
          table,
          filter: filterString,
        },
        (payload) => {
          const rows = payload.new ? [payload.new] : [];
          callback(rows);
        },
      )
      .on(
        'postgres_changes',
        {
          event: 'UPDATE',
          schema: 'public',
          table,
          filter: filterString,
        },
        (payload) => {
          callback([payload.new]);
        },
      )
      .subscribe((status) => {
        if (status === 'CHANNEL_ERROR') {
          // Log but don't crash the UI
          console.warn(`Realtime error for table ${table}`);
        }
        // Other statuses (CONNECTED, TIMEOUT, etc.) are handled by the SDK
      });

    channels.set(table, channel);
    return channel;
  }

  /**
   * Unsubscribe from all tables.
   * Call this when the view using these subscriptions unmounts.
   */
  function cleanup() {
    for (const [, channel] of channels) {
      channel.unsubscribe();
    }
    channels.clear();
  }

  // ---- Table-specific subscriptions (lazy: only subscribe if callback provided) ----

  if (onStockUnits) {
    subscribeTable('stock_units', onStockUnits);
  }
  if (onScans) {
    subscribeTable('scans', onScans);
  }
  if (onCardRequests) {
    subscribeTable('card_requests', onCardRequests);
  }
  if (onStockMovements) {
    subscribeTable('stock_movements', onStockMovements);
  }

  return {
    subscribeTable,
    cleanup,
  };
}

/** Simple in-memory cache: key -> {value, timestamp} */
const realtimeCache = new Map();
const CACHE_TTL_MS = 60_000; // 60 seconds

/**
 * Get cached value if fresh, otherwise return undefined.
 */
function getCached(key) {
  const entry = realtimeCache.get(key);
  if (!entry) return undefined;
  if (Date.now() - entry.timestamp > CACHE_TTL_MS) {
    realtimeCache.delete(key);
    return undefined;
  }
  return entry.value;
}

/**
 * Set cached value with current timestamp.
 */
function setCached(key, value) {
  realtimeCache.set(key, { value, timestamp: Date.now() });
}

/** Invalidate cache for a given key. */
function invalidateCache(key) {
  realtimeCache.delete(key);
}
