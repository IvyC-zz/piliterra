package com.ivyczz.piliterra

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/** Read only the primary-storage subtree explicitly selected for this import. */
internal class CacheImportChannel(private val activity: Activity, messenger: BinaryMessenger) {
    companion object {
        const val REQUEST_TREE = 0x5049
        private const val AUTHORITY = "com.android.externalstorage.documents"
        private const val READ = Intent.FLAG_GRANT_READ_URI_PERMISSION
    }

    private val resolver get() = activity.contentResolver
    private val channel = MethodChannel(messenger, "piliterra/cache_import")
    private val io = Executors.newSingleThreadExecutor()
    private var pending: Pair<String, MethodChannel.Result>? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "authorize" -> try {
                    authorize(call.string("path"), result)
                } catch (e: Exception) {
                    result.error("authorization", e.message, null)
                }
                "list", "readText", "copyFile" -> io.execute {
                    try {
                        val value = read(call)
                        activity.runOnUiThread { result.success(value) }
                    } catch (e: Exception) {
                        activity.runOnUiThread { result.error("cache_read", e.message, null) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun MethodCall.string(key: String) = requireNotNull(argument<String>(key))

    private fun treeId(path: String): String {
        val volume = Environment.getExternalStorageDirectory().absolutePath + "/"
        require(path.startsWith(volume))
        val relative = path.removePrefix(volume)
        require(relative.split('/').all(::safeName))
        return "primary:$relative"
    }

    private fun matches(uri: Uri, id: String) = uri.scheme == "content" && uri.authority == AUTHORITY &&
        uri.pathSegments.size == 2 && uri.pathSegments.first() == "tree" && DocumentsContract.getTreeDocumentId(uri) == id

    private fun grant(id: String) = resolver.persistedUriPermissions.firstOrNull {
        it.isReadPermission && matches(it.uri, id)
    }?.uri

    private fun authorize(path: String, result: MethodChannel.Result) {
        val id = treeId(path)
        if (grant(id) != null) return result.success(true)
        if (pending != null) return result.success(false)
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(READ or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            intent.putExtra(DocumentsContract.EXTRA_INITIAL_URI, DocumentsContract.buildDocumentUri(AUTHORITY, id))
        }
        activity.startActivityForResult(intent, REQUEST_TREE)
        pending = id to result
    }

    fun onTreeSelected(resultCode: Int, data: Intent?) {
        val (id, result) = pending ?: return
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || !matches(uri, id)) return result.success(false)
        try {
            resolver.takePersistableUriPermission(uri, READ)
            result.success(true)
        } catch (_: SecurityException) {
            result.success(false)
        }
    }

    private fun safeName(name: String) = name.isNotEmpty() && name != "." && name != ".." &&
        '/' !in name && '\\' !in name && '\u0000' !in name

    private fun children(tree: Uri, id: String): Map<String, Boolean> {
        val uri = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
        val columns = arrayOf(Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE, Document.COLUMN_DOCUMENT_ID)
        val entries = mutableMapOf<String, Boolean>()
        requireNotNull(resolver.query(uri, columns, null, null, null)).use { cursor ->
            while (cursor.moveToNext()) {
                val name = cursor.getString(0)
                require(safeName(name) && cursor.getString(2) == "$id/$name") { "无效的缓存文件名" }
                require(entries.put(name, cursor.getString(1) == Document.MIME_TYPE_DIR) == null) { "存在重复文件名" }
            }
        }
        return entries
    }

    private fun read(call: MethodCall): Any? {
        val root = call.string("root")
        val id = treeId(root)
        val tree = requireNotNull(grant(id)) { "请重新授权缓存目录" }
        val relative = call.string("relative")
        if (call.method == "list" && relative.isEmpty()) return children(tree, id)
        require(relative.split('/').all(::safeName))
        val childId = "$id/$relative"
        if (call.method == "list") return children(tree, childId)
        val uri = DocumentsContract.buildDocumentUriUsingTree(tree, childId)
        val input = requireNotNull(resolver.openInputStream(uri)) { "无法打开缓存文件" }
        input.use {
            if (call.method == "readText") return it.bufferedReader().readText()
            val target = File(call.string("target"))
            val privateDirs = listOf(activity.cacheDir, activity.filesDir) + activity.getExternalFilesDirs(null).filterNotNull()
            require(target.canonicalPath == target.path && privateDirs.any { dir ->
                target.path.startsWith(dir.canonicalPath + "/")
            })
            require(target.createNewFile()) { "目标文件已存在" }
            try {
                target.outputStream().use { output -> input.copyTo(output) }
            } catch (e: Exception) {
                target.delete()
                throw e
            }
        }
        return null
    }

    fun close() {
        channel.setMethodCallHandler(null)
        pending?.second?.success(false)
        pending = null
        io.shutdown()
    }
}
