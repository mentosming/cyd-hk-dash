package com.kmai.hkcardash.data.store

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import com.kmai.hkcardash.data.kmb.KmbEtaSnapshot
import com.kmai.hkcardash.data.kmb.KmbSelection
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

private val Context.hkCarDashDataStore: DataStore<Preferences> by preferencesDataStore(
    name = "hk_cardash_kmb_prefs",
)

data class PersistedKmbState(
    val selection: KmbSelection? = null,
    val liveSnapshot: KmbEtaSnapshot? = null,
)

/**
 * Shared persistence for the user's selected KMB route/direction/stop and the
 * latest truthful live ETA snapshot. Read by both the Compose app and the
 * Jetpack Glance Home Screen Widget.
 */
class KmbPreferencesStore internal constructor(
    private val dataStore: DataStore<Preferences>,
) {
    constructor(context: Context) : this(context.hkCarDashDataStore)

    private val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
    }

    val stateFlow: Flow<PersistedKmbState> = dataStore.data.map { prefs ->
        val selection = prefs[KEY_SELECTION]?.let(::decodeSelection)
        val snapshot = prefs[KEY_LIVE_SNAPSHOT]?.let(::decodeSnapshot)
            ?.takeIf { !it.isDemo } // Safety guard: never read demo payloads as live cache.
        val matchingSnapshot = if (
            selection != null &&
            snapshot != null &&
            snapshot.selection.selectionKey == selection.selectionKey
        ) {
            snapshot
        } else {
            null
        }
        PersistedKmbState(
            selection = selection,
            liveSnapshot = matchingSnapshot,
        )
    }

    suspend fun readCurrent(): PersistedKmbState = stateFlow.first()

    suspend fun saveSelection(selection: KmbSelection) {
        dataStore.edit { prefs ->
            prefs[KEY_SELECTION] = json.encodeToString(selection)
            // Clear stale snapshot if it belonged to a different stop/route.
            val existing = prefs[KEY_LIVE_SNAPSHOT]?.let(::decodeSnapshot)
            if (existing != null && existing.selection.selectionKey != selection.selectionKey) {
                prefs.remove(KEY_LIVE_SNAPSHOT)
            }
        }
    }

    /**
     * Atomically writes [snapshot] to [KEY_LIVE_SNAPSHOT] only if the currently
     * persisted [KEY_SELECTION] has the same `selectionKey`. Never modifies
     * [KEY_SELECTION], preventing an in-flight fetch for a prior stop from
     * overwriting a newer user selection.
     *
     * @return `true` if the snapshot matched the persisted selection and was stored.
     */
    suspend fun saveLiveSnapshot(snapshot: KmbEtaSnapshot): Boolean {
        require(!snapshot.isDemo) { "Demo snapshots must never be stored in the live cache." }
        var saved = false
        dataStore.edit { prefs ->
            val currentSelection = prefs[KEY_SELECTION]?.let(::decodeSelection)
            if (currentSelection != null && currentSelection.selectionKey == snapshot.selection.selectionKey) {
                prefs[KEY_LIVE_SNAPSHOT] = json.encodeToString(snapshot)
                saved = true
            }
        }
        return saved
    }

    suspend fun clearAll() {
        dataStore.edit { prefs ->
            prefs.remove(KEY_SELECTION)
            prefs.remove(KEY_LIVE_SNAPSHOT)
        }
    }

    private fun decodeSelection(raw: String): KmbSelection? = try {
        json.decodeFromString<KmbSelection>(raw)
    } catch (_: Exception) {
        null
    }

    private fun decodeSnapshot(raw: String): KmbEtaSnapshot? = try {
        json.decodeFromString<KmbEtaSnapshot>(raw)
    } catch (_: Exception) {
        null
    }

    companion object {
        private val KEY_SELECTION = stringPreferencesKey("kmb_selection_v1")
        private val KEY_LIVE_SNAPSHOT = stringPreferencesKey("kmb_live_snapshot_v1")
    }
}
