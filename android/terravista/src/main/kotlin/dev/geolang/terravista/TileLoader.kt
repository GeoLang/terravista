package dev.geolang.terravista

import android.util.Log
import java.io.IOException

private const val TAG = "TerraVista"

internal class SourceTile(
    val source: String,
    val z: Int,
    val x: Int,
    val y: Int,
    val url: String,
    val isReadable: (ByteArray) -> Boolean,
)

internal class LoadedTile(val tile: SourceTile, val body: ByteArray)

internal class TileLoader(
    private val regionStore: RegionStore,
    private val tileStore: TileStore,
    private val fetch: (String) -> ByteArray?,
) {

    fun loadFirstAvailable(tiles: List<SourceTile>): LoadedTile? =
        tiles.firstNotNullOfOrNull { tile -> load(tile)?.let { LoadedTile(tile, it) } }

    private fun load(tile: SourceTile): ByteArray? {
        regionStore.read(tile)?.let { return it }
        tileStore.read(tile.source, tile.z, tile.x, tile.y)
            ?.takeIf(tile.isReadable)
            ?.let { return it }
        val body = fetchReadable(fetch, tile) ?: return null
        tileStore.write(tile.source, tile.z, tile.x, tile.y, body)
        return body
    }
}

internal fun fetchReadable(fetch: (String) -> ByteArray?, tile: SourceTile): ByteArray? {
    val body = try {
        fetch(tile.url)
    } catch (e: IOException) {
        Log.w(TAG, "${tile.url} failed: $e")
        null
    } ?: return null
    if (tile.isReadable(body)) return body
    Log.w(TAG, "${tile.url} answered 200 with ${body.size} bytes that are not a tile")
    return null
}
