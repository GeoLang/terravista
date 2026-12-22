package dev.geolang.terravista

import java.io.File
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class TileLoaderTest {

    @get:Rule
    val folder = TemporaryFolder()

    private val image = byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47)
    private val errorPage = "<html>busy</html>".toByteArray()

    private val answers = HashMap<String, ByteArray>()
    private val fetched = CopyOnWriteArrayList<String>()

    private fun fetch(url: String): ByteArray? {
        fetched.add(url)
        return answers[url]
    }

    private val cacheRoot by lazy { folder.newFolder("cache") }
    private val regionRoot by lazy { folder.newFolder("regions") }
    private val regionStore by lazy { RegionStore(regionRoot, ::fetch) }
    private val loader by lazy {
        TileLoader(regionStore, TileStore(cacheRoot, maxBytes = 1_000_000), ::fetch)
    }

    private fun tile(source: String, z: Int, x: Int, y: Int) =
        SourceTile(source, z, x, y, "$source/$z/$x/$y") { it.contentEquals(image) }

    private fun load(vararg tiles: SourceTile) = loader.loadFirstAvailable(tiles.toList())

    @Test
    fun anErrorPageIsNotKeptAsATile() {
        val tile = tile("osm", 3, 1, 2)
        answers[tile.url] = errorPage
        assertNull(load(tile))
        answers[tile.url] = ByteArray(0)
        assertNull(load(tile))

        answers[tile.url] = image
        assertArrayEquals(image, load(tile)?.body)

        answers.clear()
        assertArrayEquals(image, load(tile)?.body)
        assertEquals(3, fetched.size)
    }

    @Test
    fun anErrorPageAlreadyOnDiskIsFetchedAgain() {
        val tile = tile("osm", 3, 1, 2)
        assertTrue(writeTile(File(cacheRoot, "osm"), 3, 1, 2, errorPage))
        answers[tile.url] = image

        assertArrayEquals(image, load(tile)?.body)
        assertArrayEquals(image, readTile(File(cacheRoot, "osm"), 3, 1, 2))
    }

    @Test
    fun aTileIsStoredUnderTheSourceItWasRequestedFrom() {
        val tile = tile("osm", 3, 1, 2)
        answers[tile.url] = image

        assertEquals("osm", load(tile)?.tile?.source)
        assertNull(load(tile("satellite", 3, 1, 2)))
        assertEquals(listOf("osm"), cacheRoot.list()?.toList())
    }

    @Test
    fun aSavedParentStandsInForATileNothingServes() {
        val parent = tile("osm", 14, 8, 5)
        assertTrue(writeTile(File(cacheRoot, "osm"), 14, 8, 5, image))

        val loaded = load(tile("osm", 16, 33, 22), tile("osm", 15, 16, 11), parent)

        assertEquals(parent, loaded?.tile)
        assertEquals(listOf("osm/16/33/22", "osm/15/16/11"), fetched)
    }

    @Test
    fun aParentIsReadFromDiskWithNoNetwork() {
        assertTrue(writeTile(File(cacheRoot, "osm"), 14, 8, 5, image))
        val offline = TileLoader(regionStore, TileStore(cacheRoot, maxBytes = 1_000_000)) {
            throw IOException("no route to host")
        }

        val loaded = offline.loadFirstAvailable(listOf(tile("osm", 15, 16, 11), tile("osm", 14, 8, 5)))

        assertEquals(14, loaded?.tile?.z)
    }

    @Test
    fun theFirstTileWrittenIsCountedOnce() {
        val store = TileStore(cacheRoot, maxBytes = 1_000_000)

        store.write("osm", 3, 1, 2, image)

        assertEquals(image.size.toLong(), store.sizeBytes())
    }

    @Test
    fun aFirstWriteOverASavedTileCountsOnlyTheNewBytes() {
        assertTrue(writeTile(File(cacheRoot, "osm"), 3, 1, 2, errorPage))
        val store = TileStore(cacheRoot, maxBytes = 1_000_000)

        store.write("osm", 3, 1, 2, image)
        store.write("osm", 3, 1, 3, image)

        assertEquals(2L * image.size, store.sizeBytes())
    }

    @Test
    fun aRegionDoesNotSaveAnErrorPage() {
        val served = tile("osm", 1, 0, 0)
        val broken = tile("osm", 1, 1, 0)
        answers[served.url] = image
        answers[broken.url] = errorPage
        val region = OfflineRegion(
            name = "home",
            minLatitude = 0.0,
            minLongitude = -180.0,
            maxLatitude = 85.0,
            maxLongitude = 180.0,
            minZoom = 1,
            maxZoom = 1,
            tileCount = 0,
            sizeBytes = 0,
        )

        regionStore.download(region, listOf(served, broken), RegionDownload(), listener = null)

        assertEquals(listOf(1), regionStore.regions().map { it.tileCount })
        assertArrayEquals(image, regionStore.read(served))
        assertNull(regionStore.read(broken))
    }
}
