/**
 * Reads the Zone -> Region -> Outlet -> User tree and the scan counters.
 *
 * Every query goes through PostgREST, so the rows returned are already limited
 * by Row Level Security to what the signed-in user may see:
 *   sales_rep   own scans, own outlet's team
 *   team_leader own outlet
 *   supervisor  whole zone
 *   admin       everything
 *
 * The query shapes are unchanged from the Neon build; only the client is
 * different, because both expose the same PostgREST API.
 */
import { supabase, unwrap } from './supabase.js';
import { getCached, setCached, invalidateCache } from './realtime.js';

/**
 * The signed-in user's own scope (outlet / region / zone names).
 *
 * `v_my_profile` exposes `username` (the login) rather than an email: accounts
 * are username-based, and the synthetic email is an implementation detail we
 * never show.
 */
export async function fetchProfile() {
  const rows = unwrap(
    await supabase()
      .from('v_my_profile')
      .select('user_id,username,full_name,phone,role,outlet_id,outlet_name,region_id,region_name,zone_id,zone_name,team_leader_id,team_leader_name,active'),
  );
  return rows?.[0] ?? null;
}

/** Zone tree, with the current user's permissions already applied. */
export async function fetchTree() {
  const [zones, regions, outlets] = await Promise.all([
    supabase().from('zones').select('id,name').order('name', { ascending: true }),
    supabase().from('regions').select('id,name,zone_id').order('name', { ascending: true }),
    supabase().from('outlets').select('id,name,region_id').order('name', { ascending: true }),
  ]);
  return {
    zones: unwrap(zones) ?? [],
    regions: unwrap(regions) ?? [],
    outlets: unwrap(outlets) ?? [],
  };
}

/**
 * Leaderboard: how many SIMs each sales rep has opened.
 * `v_rep_scan_counts` aggregates scans per rep with their outlet/region/zone.
 */
export async function fetchRepCounts() {
  return (
    unwrap(
      await supabase()
        .from('v_rep_scan_counts')
        .select('user_id,full_name,username,role,active,outlet_id,outlet_name,region_id,region_name,zone_id,zone_name,team_leader_name,scans_today,scans_total')
        .order('scans_today', { ascending: false }),
    ) ?? []
  );
}

export async function fetchUsers() {
  return (
    unwrap(
      await supabase()
        .from('users')
        .select('id,username,full_name,phone,role,outlet_id,region_id,team_leader_id,active')
        .order('full_name', { ascending: true }),
    ) ?? []
  );
}

/**
 * Recent scans from the flat reporting view (already scoped by RLS).
 *
 * `v_scan_records` has no device columns any more: v5 removed the device model,
 * so every scan belongs to a person.
 */
export async function fetchScans(limit = 200) {
  return (
    unwrap(
      await supabase()
        .from('v_scan_records')
        .select('id,iccid,customer_name,primary_number,secondary_number,created_at,updated_at,sales_rep_id,sales_rep_name,outlet_name,region_name,zone_name,card_status,card_damaged')
        .order('created_at', { ascending: false })
        .limit(limit),
    ) ?? []
  );
}

/**
 * Deleted scans, newest deletion first.
 *
 * Written by the scans_audit_delete trigger. Read-only by design: there is no
 * insert/update/delete policy, so nobody can rewrite history through the API.
 * RLS: admin anywhere, supervisor their zone, counter manager their outlet.
 */
export async function fetchDeletions(limit = 300) {
  return (
    unwrap(
      await supabase()
        .from('scan_deletions')
        .select('id,scan_id,iccid,customer_name,primary_number,secondary_number,sales_rep_name,outlet_name,scan_created_at,deleted_at,deleted_by_username')
        .order('deleted_at', { ascending: false })
        .limit(limit),
    ) ?? []
  );
}



/**
 * Deletes a scan.
 *
 * Who may is enforced by the `scans_delete` policy: admin anywhere, supervisor
 * in their zone, counter manager in their outlet. A sales rep cannot delete at all,
 * including their own rows -- history is the office's to remove.
 */
export async function deleteScan(scanId, reason = null) {
  // The card must be released first, so this is a server function rather than a
  // table delete: stock_registered_needs_scan refuses a registered card with no scan.
  const { data, error } = await supabase().rpc('delete_scan', {
    p_scan: scanId,
    p_reason: reason,
  });
  if (error) throw new Error(error.message);
  return data ?? {};
}

/**
 * Assigns a user's profile fields (name, phone, role, outlet, counter manager).
 * Admin, supervisor or counter manager only — enforced by RLS and by the
 * `users_guard_privileges` trigger, which blocks self-escalation.
 *
 * Note: `active` is NOT set here. Disabling must also ban the auth login, which
 * needs the service role, so it goes through the admin-user function.
 */
export async function updateUser(userId, patch) {
  const { active, ...profilePatch } = patch ?? {};
  if (active !== undefined) {
    throw new Error('Enable or disable accounts from Users & Team, which also bans the login.');
  }
  unwrap(await supabase().from('users').update(profilePatch).eq('id', userId).select());
}

/** Dashboard totals for the current scope. */
export function summarise(rows) {
  const today = rows.reduce((sum, r) => sum + Number(r.scans_today ?? 0), 0);
  const total = rows.reduce((sum, r) => sum + Number(r.scans_total ?? 0), 0);
  return { scansToday: today, scansTotal: total, people: rows.length };
}

/**
 * Every outlet the caller may see, with its people.
 * RLS on the view's base tables decides the scope: a region supervisor gets
 * every outlet in their region, a counter manager only their own.
 */
export async function fetchOutletOverview() {
  return (
    unwrap(
      await supabase()
        .from('v_outlet_overview')
        .select('outlet_id,outlet_name,region_id,region_name,zone_name,reps,team_leaders,active_users')
        .order('outlet_name', { ascending: true }),
    ) ?? []
  );
}
/**
 * SIM cards opened per sales rep: today, this month and all time.
 * One row per person, so the supervisor can see who is producing.
 */
export async function fetchRepSimReport() {
  return (
    unwrap(
      await supabase()
        .from('v_rep_sim_report')
        .select('user_id,full_name,username,role,active,outlet_id,outlet_name,region_name,team_leader_name,sims_today,sims_month,sims_total,last_scan_at')
        .order('sims_month', { ascending: false }),
    ) ?? []
  );
}
// ------------------------------------------------------------- inventory ---

/** Per-rep SIM balance: issued, registered, remaining. */
export async function fetchStockByRep() {
  return (
    unwrap(
      await supabase()
        .from('v_stock_by_rep')
        .select('user_id,full_name,username,outlet_name,region_name,issued,registered,remaining')
        .order('issued', { ascending: false }),
    ) ?? []
  );
}

/** Realtime-aware: returns cached value immediately, then updates on subscribe. */
export async function fetchStockByRepRealtime(onUpdate) {
  // Return cached value first for instant UI
  const cached = getCached('stock_by_rep');
  if (cached) {
    // Schedule a refetch in background after render
    setTimeout(fetchStockByRep, 2000);
  }
  // Subscribe to realtime changes for stock_units view
  // The view filters by RLS automatically
  const channel = supabase().channel('icc_stock_units');
  channel
    .on(
      'postgres_changes',
      {
        event: '*', // INSERT, UPDATE, DELETE
        schema: 'public',
        table: 'stock_units',
      },
      (payload) => {
        // Refresh the view data
        fetchStockByRep().then((rows) => {
          setCached('stock_by_rep', rows);
          if (onUpdate) onUpdate(rows);
        });
      },
    )
    .subscribe((status) => {
      if (status !== 'CONNECTED') {
        console.warn('Realtime stock_units subscription status:', status);
      }
    });
  return () => {
    channel.unsubscribe();
    invalidateCache('stock_by_rep');
  };
}

/** Per-outlet stock position. */
export async function fetchStockByOutlet() {
  return (
    unwrap(
      await supabase()
        .from('v_stock_by_outlet')
        .select('outlet_id,outlet_name,region_name,in_stock,issued,registered,written_off')
        .order('outlet_name', { ascending: true }),
    ) ?? []
  );
}

/** Scanned cards that were never issued to the scanning rep. */
export async function fetchStockUnassigned() {
  return (
    unwrap(
      await supabase()
        .from('v_stock_unassigned')
        .select('scan_id,iccid,sales_rep_id,sales_rep_name,created_at,unit_status,holder_user_id')
        .order('created_at', { ascending: false })
        .limit(500),
    ) ?? []
  );
}

/** Issues exactly the identifiers given (ICCID or IMSI). Returns the RPC result. */
export async function issueStockByIdentifiers(toUserId, identifiers, reason = null) {
  const { data, error } = await supabase().rpc('issue_stock_by_identifier', {
    p_to_user: toUserId,
    p_identifiers: identifiers,
    p_reason: reason,
  });
  if (error) throw new Error(error.message);
  return data ?? { issued: 0, missing: [], not_yours: [] };
}

/** Issues cards from the caller's holding to a person. Returns the count issued. */
export async function issueStock(toUserId, quantity, reason = null) {
  const { data, error } = await supabase().rpc('issue_stock', {
    p_to_user: toUserId,
    p_quantity: quantity,
    p_reason: reason,
  });
  if (error) throw new Error(error.message);
  return Number(data ?? 0);
}

/** Records a delivery and creates one unit per ICCID. Admin only. */
export async function receiveStock(code, from, to, quantity, note = null, kind = 'iccid') {
  const { data, error } = await supabase().rpc('receive_stock', {
    p_code: code,
    p_from: from,
    p_to: to,
    p_quantity: quantity,
    p_note: note,
    p_kind: kind,
  });
  if (error) throw new Error(error.message);
  return Number(data ?? 0);
}
// ------------------------------------------------------ stock requests -----

/** Requests visible to the caller: their own for a leader, all for an admin. */
export async function fetchStockRequests() {
  return (
    unwrap(
      await supabase()
        .from('v_stock_requests')
        .select('id,ref,status,item_count,note,reject_reason,created_at,reviewed_at,requested_by,requester_name,outlet_name,region_name')
        .order('created_at', { ascending: false })
        .limit(200),
    ) ?? []
  );
}

/** The records inside one request. */
export async function fetchStockRequestItems(requestId) {
  return (
    unwrap(
      await supabase()
        .from('stock_request_items')
        .select('id,imsi,iccid,status,reason')
        .eq('request_id', requestId)
        .order('id', { ascending: true })
        .limit(5000),
    ) ?? []
  );
}

/** Submit a request (counter manager only). Returns the request reference. */
export async function submitStockRequest(note, items) {
  const { data, error } = await supabase().rpc('submit_stock_request', {
    p_note: note,
    p_items: items,
  });
  if (error) throw new Error(error.message);
  return data;
}

/** Approve the given item ids; everything else in the request is rejected. */
export async function reviewStockRequest(requestId, approveIds, reason = null) {
  const { data, error } = await supabase().rpc('review_stock_request', {
    p_request: requestId,
    p_approve: approveIds,
    p_reason: reason,
  });
  if (error) throw new Error(error.message);
  return data;
}

/** Attach an ICCID to a card received by IMSI. */
export async function pairStockUnit(imsi, iccid) {
  const { data, error } = await supabase().rpc('pair_stock_unit', {
    p_imsi: imsi,
    p_iccid: iccid,
  });
  if (error) throw new Error(error.message);
  return data;
}
/** Cards currently held by one person: used to preview an issue. */
export async function fetchHeldStock(userId, limit = 2000) {
  if (!userId) return [];
  return (
    unwrap(
      await supabase()
        .from('stock_units')
        .select('id,iccid,imsi,status')
        .eq('holder_user_id', userId)
        .eq('status', 'issued')
        .order('iccid', { ascending: true, nullsFirst: false })
        .limit(limit),
    ) ?? []
  );
}


/** Assignment history: leader -> employee, with identifiers and time. */
export async function fetchStockAssignments(limit = 500) {
  return (
    unwrap(
      await supabase()
        .from('v_stock_assignments')
        .select('movement_id,iccid,imsi,quantity,team_leader_name,employee_name,employee_role,created_at')
        .order('created_at', { ascending: false })
        .limit(limit),
    ) ?? []
  );
}


/** How many requests are waiting for review (admin badge). */
export async function fetchPendingRequestCount() {
  const { count, error } = await supabase()
    .from('stock_requests')
    .select('id', { count: 'exact', head: true })
    .eq('status', 'pending');
  if (error) return 0;
  return count ?? 0;
}

// ----------------------------------------------------------- tools ---------

/** Pair many IMSIs with their ICCIDs at once. */
export async function pairStockUnits(pairs) {
  const { data, error } = await supabase().rpc('pair_stock_units', { p_pairs: pairs });
  if (error) throw new Error(error.message);
  return data ?? { paired: 0, missing: [], conflict: [], invalid: [] };
}

/** Take cards out of circulation as damaged or returned. */
export async function writeOffStock(identifiers, status, reason) {
  const { data, error } = await supabase().rpc('write_off_stock', {
    p_identifiers: identifiers,
    p_status: status,
    p_reason: reason,
  });
  if (error) throw new Error(error.message);
  return data ?? { written_off: 0, missing: [], not_yours: [], not_allowed: [] };
}

/** Every movement for one card, newest last. */
export async function fetchUnitHistory(term, limit = 200) {
  return (
    unwrap(
      await supabase()
        .from('v_stock_unit_history')
        .select('movement_id,iccid,imsi,from_status,to_status,from_name,to_name,actor_name,reason,created_at')
        .or(`iccid.ilike.%${term}%,imsi.ilike.%${term}%`)
        .order('created_at', { ascending: true })
        .limit(limit),
    ) ?? []
  );
}

/** Receive an arbitrary list of identifiers (no range maths). */
export async function receiveStockList(code, kind, ids) {
  const { data, error } = await supabase().rpc('receive_stock_list', {
    p_code: code,
    p_kind: kind,
    p_ids: ids,
  });
  if (error) throw new Error(error.message);
  return Number(data ?? 0);
}


/** Per-rep totals: held, remaining, scanned, damaged, returned. */
export async function fetchRepStockStats() {
  return (
    unwrap(
      await supabase()
        .from('v_rep_stock_stats')
        .select('user_id,full_name,username,role,active,outlet_name,region_name,team_leader_id,given,held,remaining,registered,damaged,returned,last_issue')
        .order('full_name', { ascending: true }),
    ) ?? []
  );
}

export async function fetchAssignableSalesReps() {
  return unwrap(
    await supabase()
      .from('v_assignable_sales_reps')
      .select('user_id,full_name,username,active,outlet_id,outlet_name,region_id,region_name')
      .order('full_name', { ascending: true }),
  ) ?? [];
}

/** One rep's history: assignments, scans (his and other people's), write-offs. */
export async function fetchRepStockHistory(repId, limit = 200) {
  return (
    unwrap(
      await supabase()
        .from('v_rep_history')
        .select('rep_id,iccid,imsi,occurred_at,action,other_name,by_name')
        .eq('rep_id', repId)
        .order('occurred_at', { ascending: false })
        .limit(limit),
    ) ?? []
  );
}

/** Scans where the card was assigned to a different rep at scan time. */
export async function fetchScanMismatches(limit = 1000) {
  return (
    unwrap(
      await supabase()
        .from('v_scan_mismatch')
        .select('scan_id,iccid,scanned_by_id,scanned_by_name,assigned_to_id,assigned_to_name')
        .order('scan_id', { ascending: false })
        .limit(limit),
    ) ?? []
  );
}


/** Who each scanned card was assigned to (same rep as the scanner when normal). */
export async function fetchScanAssignments(limit = 2000) {
  return (
    unwrap(
      await supabase()
        .from('v_scan_assignments')
        .select('scan_id,iccid,scanned_by_id,scanned_by_name,assigned_to_id,assigned_to_name')
        .order('scan_id', { ascending: false })
        .limit(limit),
    ) ?? []
  );
}

/**
 * Cards this caller may hand out, as the server decides it: his own, his outlet's
 * pool, a supervisor's whole region, and cards with his own reps.
 */
export async function fetchAvailableStock(term = '', page = 0, pageSize = 10) {
  const { data, error } = await supabase().rpc('available_stock', {
    p_term: term || null,
    p_limit: pageSize,
    p_offset: page * pageSize,
  });
  if (error) throw new Error(error.message);

  const rows = data ?? [];
  return { rows, total: Number(rows[0]?.total ?? 0) };
}

/** How many cards this outlet (or region, for a supervisor) can hand out. */
export async function fetchOutletPool() {
  const { data, error } = await supabase().rpc('my_outlet_pool');
  if (error) throw new Error(error.message);
  return Number(data?.cards ?? 0);
}

/** Attach existing scans to cards that were just loaded. */
export async function linkScansToStock(identifiers) {
  const { data, error } = await supabase().rpc('link_scans_to_stock', {
    p_identifiers: identifiers ?? null,
  });
  if (error) throw new Error(error.message);
  return data ?? { linked: 0, already: 0, unmatched: 0 };
}

/** Batches, newest first, with how many cards each still holds. */
export async function fetchBatches(limit = 50) {
  return (
    unwrap(
      await supabase()
        .from('v_stock_batches')
        .select('id,code,iccid_from,iccid_to,quantity,received_at,created_by,created_by_name,units,remaining,registered')
        .order('received_at', { ascending: false })
        .limit(limit),
    ) ?? []
  );
}

/** One page of a batch's cards. */
export async function fetchBatchUnits(batchId, page = 0, pageSize = 25) {
  const { data, error, count } = await supabase()
    .from('stock_units')
    .select('iccid,imsi,status', { count: 'exact' })
    .eq('batch_id', batchId)
    .order('iccid', { ascending: true })
    .range(page * pageSize, page * pageSize + pageSize - 1);
  if (error) throw new Error(error.message);
  return { rows: data ?? [], total: count ?? 0 };
}


/** Every card in a batch, for the batch dialog. */
export async function fetchBatchUnitsAll(batchId, limit = 5000) {
  return (
    unwrap(
      await supabase()
        .from('stock_units')
        .select('iccid,imsi,status')
        .eq('batch_id', batchId)
        .order('iccid', { ascending: true })
        .limit(limit),
    ) ?? []
  );
}

/** Remove a batch and its cards. Fails if scanned cards exist unless forced. */
export async function deleteStockBatch(batchId, force = false) {
  const { data, error } = await supabase().rpc('delete_stock_batch', {
    p_batch: batchId,
    p_force: force,
  });
  if (error) throw new Error(error.message);
  return data ?? { deleted: 0, scanned: 0 };
}

/** Take every unscanned card back from a rep. */
export async function returnAllFrom(userId, reason = null) {
  const { data, error } = await supabase().rpc('return_all_from', {
    p_from_user: userId,
    p_reason: reason,
  });
  if (error) throw new Error(error.message);
  return data ?? { returned: 0, missing: [], not_yours: [], already_scanned: [] };
}

// ------------------------------------------------------ card requests -----

/** Card requests, newest first. Empty status returns all. */
export async function fetchCardRequests(status = 'pending') {
  let query = supabase()
    .from('v_card_requests')
    .select('id,requested_by,kind,quantity,identifiers,note,purpose,status,created_at,reviewed_at,reject_reason,requester_name,requester_username,outlet_name,reviewer_name')
    .order('created_at', { ascending: false })
    .limit(200);

  if (status) query = query.eq('status', status);
  return unwrap(await query) ?? [];
}

/** Approve or reject a card request. */
export async function reviewCardRequest(id, approve, reason = null) {
  const { data, error } = await supabase().rpc('review_card_request', {
    p_request: id,
    p_approve: approve,
    p_reason: reason,
  });
  if (error) throw new Error(error.message);
  return data ?? {};
}

/** How many card requests are waiting for this viewer. */
export async function fetchPendingCardRequests() {
  const { count, error } = await supabase()
    .from('v_card_requests')
    .select('id', { count: 'exact', head: true })
    .eq('status', 'pending');
  if (error) return 0;
  return count ?? 0;
}

/** Cards waiting in the Returned Cards quarantine, scoped by role on the server. */
export async function fetchReturnedCards(limit = 500) {
  const { data, error } = await supabase().rpc('returned_cards', { p_limit: limit });
  if (error) throw new Error(error.message);
  return data ?? [];
}

/** Resolve a returned card: fixed -> original outlet pool, unfixable -> damaged. */
export async function resolveReturnedCard(identifier, outcome, reason = null) {
  const { data, error } = await supabase().rpc('resolve_return', {
    p_identifier: identifier,
    p_outcome: outcome,
    p_reason: reason,
  });
  if (error) throw new Error(error.message);
  return data ?? {};
}

/** Cards taken out of circulation, newest first, with who and why. */
export async function fetchWrittenOff(limit = 500) {
  const { data, error } = await supabase()
    .from('v_stock_unit_history')
    .select('iccid,imsi,to_status,reason,actor_name,created_at')
    .in('to_status', ['damaged', 'returned'])
    .order('created_at', { ascending: false })
    .limit(limit);
  if (error) throw new Error(error.message);
  return data ?? [];
}

/** Cards a rep currently holds (unscanned), for take-back. */
export async function fetchRepHeldCards(userId, limit = 200) {
  const { data, error } = await supabase()
    .from('stock_units')
    .select('iccid,imsi,status')
    .eq('holder_user_id', userId)
    .eq('status', 'issued')
    .order('iccid', { ascending: true })
    .limit(limit);
  if (error) throw new Error(error.message);
  return data ?? [];
}

/** Take specific cards back from a rep to the caller. */
export async function returnCardsFrom(userId, identifiers) {
  const results = [];
  for (const identifier of identifiers) {
    const { data, error } = await supabase().rpc('report_card', {
      p_identifier: identifier,
      p_status: 'returned',
      p_reason: 'Normal return',
      p_note: null,
    });
    if (error) throw new Error(error.message);
    results.push(data ?? {});
  }
  return { returned: results.length, results };
}


/** Put a repaired card back into the warehouse. */
export async function restoreStock(identifier, reason = 'repaired') {
  const { data, error } = await supabase().rpc('restore_stock', {
    p_identifier: identifier,
    p_reason: reason,
  });
  if (error) throw new Error(error.message);
  return data ?? {};
}

/** One rep's request history (used by the rep dialog). */
export async function fetchRepRequests(userId, limit = 20) {
  return (
    unwrap(
      await supabase()
        .from('v_card_requests')
        .select('id,kind,quantity,status,purpose,reject_reason,created_at,reviewed_at,reviewer_name')
        .eq('requested_by', userId)
        .order('created_at', { ascending: false })
        .limit(limit),
    ) ?? []
  );
}




/** The outlet pool as a list, newest first. */
export async function fetchOutletStock(term = '', page = 0, pageSize = 50) {
  const { data, error } = await supabase().rpc('outlet_stock_list', {
    p_term: term || null,
    p_limit: pageSize,
    p_offset: page * pageSize,
  });
  if (error) throw new Error(error.message);
  const rows = data ?? [];
  return { rows, total: Number(rows[0]?.total ?? 0) };
}

/** Cards that are mine but were scanned by somebody else. */
export async function fetchMyScannedByOthers() {
  const { data, error } = await supabase().rpc('my_scanned_by_others');
  if (error) throw new Error(error.message);
  return data ?? [];
}

/** Snapshot stock_units (admin only). */
export async function backupStock(note = null) {
  const { data, error } = await supabase().rpc('backup_stock', { p_note: note });
  if (error) throw new Error(error.message);
  return data ?? {};
}

export async function fetchStockBackups() {
  const { data, error } = await supabase().rpc('stock_backup_list');
  if (error) throw new Error(error.message);
  return data ?? [];
}


/** Cards a rep handed back, for the leader's log. */
export async function fetchOutletReturns(limit = 100) {
  const { data, error } = await supabase().rpc('outlet_returns', { p_limit: limit });
  if (!error) return data ?? [];

  // outlet_returns arrived in v75. An older database (or a stale PostgREST
  // schema cache) must not blank the tab: the movement history has existed
  // since v25 and follows the same RLS scope.
  if (!/schema cache|does not exist|Could not find the function/i.test(error.message ?? '')) {
    throw new Error(error.message);
  }

  const { data: rows, error: historyError } = await supabase()
    .from('v_stock_unit_history')
    .select('iccid,imsi,from_name,reason,created_at')
    .eq('to_status', 'returned')
    .order('created_at', { ascending: false })
    .limit(limit);
  if (historyError) throw new Error(historyError.message);
  return (rows ?? []).map((r) => ({
    iccid: r.iccid,
    imsi: r.imsi,
    rep_name: r.from_name,
    outlet_name: null,
    reason: r.reason,
    returned_at: r.created_at,
  }));
}


/** Every pool card in the supervisor's region, per outlet. */
export async function fetchRegionStock(limit = 200) {
  const { data, error } = await supabase().rpc('region_stock', { p_limit: limit });
  if (error) throw new Error(error.message);
  return data ?? [];
}

/** Move a pool card to another outlet of the same region. */
export async function movePoolCard(identifier, outletId) {
  const { data, error } = await supabase().rpc('move_pool_card', {
    p_identifier: identifier,
    p_outlet: outletId,
  });
  if (error) throw new Error(error.message);
  return data ?? {};
}


/** The card is real: create it from the scan, give it to the scanner, register it. */
export async function adoptScan(iccid) {
  const { data, error } = await supabase().rpc('adopt_scan', { p_iccid: iccid });
  if (error) throw new Error(error.message);
  return data ?? {};
}

/** Not our card: hide the scan from Reconciliation, keep it in the history. */
export async function dismissScan(scanId, reason) {
  const { data, error } = await supabase().rpc('dismiss_scan', {
    p_scan: scanId,
    p_reason: reason,
  });
  if (error) throw new Error(error.message);
  return data ?? {};
}


/** Scans waiting in Reconciliation, scoped to the caller. */
export async function fetchReconciliationCount() {
  const { data, error } = await supabase().rpc('reconciliation_count');
  if (error) throw new Error(error.message);
  return Number(data ?? 0);
}


/** Add cards that were never in inventory to my outlet stock. */
export async function leaderAddToStock(identifiers) {
  const { data, error } = await supabase().rpc('leader_add_to_stock', {
    p_identifiers: identifiers,
  });
  if (error) throw new Error(error.message);
  return data ?? {};
}

/** The cards of the most recent assignment to me. */
export async function fetchLastIssueCards() {
  const { data, error } = await supabase().rpc('last_issue_cards');
  if (error) throw new Error(error.message);
  return data ?? [];
}


/** Cards currently in the damaged list (waiting to be fixed or left damaged). */
export async function fetchDamagedCards(limit = 300) {
  const { data, error } = await supabase().rpc('damaged_cards', { p_limit: limit });
  if (error) throw new Error(error.message);
  return data ?? [];
}

/** One outlet's team (active sales reps + Counter Manager) with phones.
 * Read-only RPC; a Counter Manager may look at any outlet in his own region. */
export async function fetchOutletTeamStats(outletId) {
  const { data, error } = await supabase().rpc('outlet_team_stats', { p_outlet: outletId || null });
  if (error) throw new Error(error.message);
  return Array.isArray(data) ? data : [];
}