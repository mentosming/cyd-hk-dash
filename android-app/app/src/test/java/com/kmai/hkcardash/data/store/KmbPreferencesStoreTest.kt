package com.kmai.hkcardash.data.store

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import com.kmai.hkcardash.data.kmb.KmbArrival
import com.kmai.hkcardash.data.kmb.KmbEtaSnapshot
import com.kmai.hkcardash.data.kmb.KmbSelection
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

@OptIn(ExperimentalCoroutinesApi::class)
class KmbPreferencesStoreTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    private val selectionA = KmbSelection(
        route = "1A",
        bound = "O",
        serviceType = "1",
        stopId = "STOP_A",
        stopNameTc = "旺角鐵路站",
        destTc = "尖沙咀碼頭",
    )

    private val selectionB = KmbSelection(
        route = "6",
        bound = "I",
        serviceType = "1",
        stopId = "STOP_B",
        stopNameTc = "美孚總站",
        destTc = "荔枝角",
    )

    @Test
    fun saveLiveSnapshotDoesNotWriteSelectionWhenUnsetOrMismatched() = runTest {
        val dataStore = PreferenceDataStoreFactory.create(
            scope = backgroundScope,
            produceFile = { File(tempFolder.root, "prefs_mismatch.preferences_pb") },
        )
        val store = KmbPreferencesStore(dataStore)

        val snapshotA = KmbEtaSnapshot(
            selection = selectionA,
            fetchedAtEpochMillis = 1_000L,
            arrivals = listOf(KmbArrival(etaSeq = 1, arrivalEpochMillis = 61_000L)),
            isDemo = false,
        )

        // When no selection is persisted, saveLiveSnapshot must not create KEY_SELECTION.
        assertFalse(store.saveLiveSnapshot(snapshotA))
        val afterUnset = store.readCurrent()
        assertNull(afterUnset.selection)
        assertNull(afterUnset.liveSnapshot)

        // Persist selectionB, then attempt to save stale snapshotA -> rejected without altering selectionB.
        store.saveSelection(selectionB)
        assertFalse(store.saveLiveSnapshot(snapshotA))
        val afterMismatch = store.readCurrent()
        assertEquals(selectionB, afterMismatch.selection)
        assertNull(afterMismatch.liveSnapshot)
    }

    @Test
    fun saveLiveSnapshotStoresSnapshotWhenSelectionMatchesWithoutOverwritingSelection() = runTest {
        val dataStore = PreferenceDataStoreFactory.create(
            scope = backgroundScope,
            produceFile = { File(tempFolder.root, "prefs_match.preferences_pb") },
        )
        val store = KmbPreferencesStore(dataStore)

        val persistedSelection = selectionA.copy(destTc = "原定目的地")
        store.saveSelection(persistedSelection)

        val snapshotWithDifferentDest = KmbEtaSnapshot(
            selection = selectionA.copy(destTc = "尖沙咀碼頭"),
            fetchedAtEpochMillis = 2_000L,
            arrivals = listOf(KmbArrival(etaSeq = 1, arrivalEpochMillis = 122_000L)),
            isDemo = false,
        )

        assertTrue(store.saveLiveSnapshot(snapshotWithDifferentDest))
        val current = store.readCurrent()
        // KEY_SELECTION was NOT overwritten by saveLiveSnapshot.
        assertEquals("原定目的地", current.selection?.destTc)
        assertNotNull(current.liveSnapshot)
        assertEquals(2_000L, current.liveSnapshot?.fetchedAtEpochMillis)
    }
}
