package com.danqing.novel_reader

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    private var openChannel: MethodChannel? = null
    private var pendingPath: String? = null
    private var dartReady = false

    /** 音量键翻页：只在阅读页由 Dart 侧打开，其余页面音量键正常调音量。 */
    private var volumeChannel: MethodChannel? = null
    private var volumePagingEnabled = false

    private lateinit var oneDriveTree: OneDriveTree
    private var pendingTreePick: MethodChannel.Result? = null

    /** 「从本地文件夹导入」的目录选择结果 */
    private var pendingBookFolderPick: MethodChannel.Result? = null

    /** 微软 OAuth 回跳（danqingreader://auth/callback），等待 Dart 侧取走。 */
    private var pendingAuthRedirect: String? = null

    companion object {
        private const val REQUEST_PICK_TREE = 4311
        private const val REQUEST_PICK_BOOK_FOLDER = 4312
        private val BOOK_FILE = Regex(
            "\\.(txt|md|epub|mobi|azw3|azw|pdf|docx|odt|fb2|rtf|html?)$",
            RegexOption.IGNORE_CASE,
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.danqing.novel_reader/app_paths")
            .setMethodCallHandler { call, result ->
                if (call.method == "appDataDirectory") {
                    result.success(filesDir.absolutePath)
                } else {
                    result.notImplemented()
                }
            }

        openChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.danqing.novel_reader/open_file")

        volumeChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.danqing.novel_reader/volume_paging")
        volumeChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "setEnabled" -> {
                    volumePagingEnabled = call.arguments as? Boolean ?: false
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        openChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getPendingFile" -> {
                    val path = pendingPath
                    pendingPath = null
                    result.success(path)
                }
                "notifyReady" -> {
                    dartReady = true
                    val path = pendingPath
                    if (path != null) {
                        pendingPath = null
                        openChannel?.invokeMethod("openFile", path)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        oneDriveTree = OneDriveTree(applicationContext)

        // 真正的整目录扫描：系统目录授权后递归遍历，把书复制到缓存再交给 Dart 入库
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.danqing.novel_reader/folder_import")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickFolder" -> pickBookFolder(result)
                    "scanFolder" -> {
                        val raw = (call.arguments as? Map<*, *>)?.get("uri") as? String
                        if (raw.isNullOrBlank()) {
                            result.error("folder_import", "缺少目录 URI", null)
                        } else {
                            val uri = Uri.parse(raw)
                            Thread {
                                try {
                                    val data = scanBookFolder(uri)
                                    runOnUiThread { result.success(data) }
                                } catch (e: Exception) {
                                    runOnUiThread {
                                        result.error("folder_import", e.message ?: "扫描文件夹失败", null)
                                    }
                                }
                            }.start()
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // 扫描版 PDF：用系统 PdfRenderer 把页面渲染成 PNG，给 Dart 侧显示/做封面
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.danqing.novel_reader/pdf_render")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pageCount" -> {
                        val path = (call.arguments as? Map<*, *>)?.get("path") as? String
                        if (path.isNullOrBlank()) {
                            result.error("pdf_render", "缺少文件路径", null)
                        } else {
                            Thread {
                                try {
                                    result.success(pdfPageCount(path))
                                } catch (e: Exception) {
                                    result.error("pdf_render", e.message ?: "读取 PDF 失败", null)
                                }
                            }.start()
                        }
                    }
                    "renderPage" -> {
                        val args = call.arguments as? Map<*, *>
                        val path = args?.get("path") as? String
                        val page = (args?.get("page") as? Number)?.toInt() ?: 0
                        val width = (args?.get("width") as? Number)?.toInt() ?: 1080
                        val out = args?.get("out") as? String
                        if (path.isNullOrBlank() || out.isNullOrBlank()) {
                            result.error("pdf_render", "缺少参数", null)
                        } else {
                            Thread {
                                try {
                                    result.success(renderPdfPage(path, page, width, out))
                                } catch (e: Exception) {
                                    result.error("pdf_render", e.message ?: "渲染 PDF 页面失败", null)
                                }
                            }.start()
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.danqing.novel_reader/web_auth")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openUrl" -> {
                        val url = call.arguments as? String
                        if (url.isNullOrBlank()) {
                            result.error("web_auth", "缺少要打开的网址", null)
                        } else {
                            try {
                                startActivity(
                                    Intent(Intent.ACTION_VIEW, Uri.parse(url))
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                                )
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("web_auth", "无法打开浏览器：${e.message}", null)
                            }
                        }
                    }
                    "takeRedirect" -> {
                        val value = pendingAuthRedirect
                        pendingAuthRedirect = null
                        result.success(value)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.danqing.novel_reader/one_drive")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickFolder" -> pickOneDriveFolder(result)
                    "check" -> {
                        val uri = parseUri(call.arguments as? Map<*, *>, result) ?: return@setMethodCallHandler
                        runTreeTask(result) {
                            mapOf(
                                "available" to oneDriveTree.isAvailable(uri),
                                "label" to oneDriveTree.displayName(uri),
                                "writable" to (oneDriveTree.hasWritePermission(uri) || hasPersistedWrite(uri)),
                                "persisted" to hasPersistedRead(uri),
                            )
                        }
                    }
                    "ensureStructure" -> {
                        val uri = parseUri(call.arguments as? Map<*, *>, result) ?: return@setMethodCallHandler
                        runTreeTask(result) {
                            val info = HashMap<String, Any?>(oneDriveTree.ensureStructure(uri))
                            info["writable"] = oneDriveTree.hasWritePermission(uri) || hasPersistedWrite(uri)
                            info
                        }
                    }
                    "list" -> {
                        val uri = parseUri(call.arguments as? Map<*, *>, result) ?: return@setMethodCallHandler
                        val folder = (call.arguments as? Map<*, *>)?.get("folder") as? String ?: "books"
                        runTreeTask(result) { oneDriveTree.list(uri, folder) }
                    }
                    "copyToLocal" -> {
                        val args = call.arguments as? Map<*, *>
                        val uri = parseUri(args, result) ?: return@setMethodCallHandler
                        val target = args?.get("targetPath") as? String
                        if (target.isNullOrBlank()) {
                            result.error("one_drive", "缺少本地目标路径", null)
                            return@setMethodCallHandler
                        }
                        runTreeTask(result) { oneDriveTree.copyToLocal(uri, target) }
                    }
                    "upload" -> {
                        val args = call.arguments as? Map<*, *>
                        val uri = parseUri(args, result) ?: return@setMethodCallHandler
                        val folder = args?.get("folder") as? String ?: "books"
                        val localPath = args?.get("localPath") as? String
                        val name = args?.get("name") as? String
                        if (localPath.isNullOrBlank() || name.isNullOrBlank()) {
                            result.error("one_drive", "缺少本地文件或文件名", null)
                            return@setMethodCallHandler
                        }
                        runTreeTask(result) {
                            oneDriveTree.upload(uri, folder, localPath, name)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun pickBookFolder(result: MethodChannel.Result) {
        if (pendingBookFolderPick != null) {
            result.error("folder_import_busy", "已经打开一个文件夹选择器", null)
            return
        }
        pendingBookFolderPick = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                        Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
                )
            }
            startActivityForResult(intent, REQUEST_PICK_BOOK_FOLDER)
        } catch (e: Exception) {
            pendingBookFolderPick = null
            result.error("folder_import", "当前系统无法打开文件夹选择器：${e.message}", null)
        }
    }

    /** 递归遍历 SAF 目录，把支持的电子书复制到缓存目录，返回本地路径 */
    private fun scanBookFolder(treeUri: Uri): Map<String, Any> {
        val outDir = File(cacheDir, "folder_import/${System.currentTimeMillis()}")
        if (!outDir.exists()) outDir.mkdirs()
        val copied = ArrayList<String>()
        var matched = 0
        val rootId = DocumentsContract.getTreeDocumentId(treeUri)

        fun uniqueTarget(name: String): File {
            val safe = name.replace(Regex("[\\\\/:*?\"<>|]"), "_").ifBlank { "book" }
            val direct = File(outDir, safe)
            if (!direct.exists()) return direct
            val dot = safe.lastIndexOf('.')
            val base = if (dot > 0) safe.substring(0, dot) else safe
            val ext = if (dot > 0) safe.substring(dot) else ""
            var i = 2
            while (true) {
                val candidate = File(outDir, "$base ($i)$ext")
                if (!candidate.exists()) return candidate
                i++
            }
        }

        fun walk(docId: String, depth: Int) {
            if (depth > 16 || copied.size >= 1000) return
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
            val cursor = try {
                contentResolver.query(
                    children,
                    arrayOf(
                        DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                        DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                        DocumentsContract.Document.COLUMN_MIME_TYPE,
                    ),
                    null, null, null,
                )
            } catch (e: Exception) {
                null
            } ?: return
            cursor.use { c ->
                while (c.moveToNext() && copied.size < 1000) {
                    val id = c.getString(0) ?: continue
                    val name = c.getString(1) ?: continue
                    val mime = c.getString(2)
                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        walk(id, depth + 1)
                        continue
                    }
                    if (!BOOK_FILE.containsMatchIn(name)) continue
                    matched++
                    val target = uniqueTarget(name)
                    val ok = try {
                        contentResolver.openInputStream(
                            DocumentsContract.buildDocumentUriUsingTree(treeUri, id),
                        )?.use { input ->
                            target.outputStream().use { output -> input.copyTo(output) }
                        }
                        target.length() > 0
                    } catch (e: Exception) {
                        false
                    }
                    if (ok) copied.add(target.absolutePath) else target.delete()
                }
            }
        }

        walk(rootId, 0)
        return mapOf("paths" to copied, "matched" to matched)
    }

    private fun pickOneDriveFolder(result: MethodChannel.Result) {
        if (pendingTreePick != null) {
            result.error("one_drive_busy", "已经打开一个文件夹选择器", null)
            return
        }
        pendingTreePick = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                        Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
                )
                putExtra("android.content.extra.SHOW_ADVANCED", true)
            }
            startActivityForResult(intent, REQUEST_PICK_TREE)
        } catch (e: Exception) {
            pendingTreePick = null
            result.error("one_drive", "当前系统无法打开文件夹选择器：${e.message}", null)
        }
    }

    private fun parseUri(args: Map<*, *>?, result: MethodChannel.Result): Uri? {
        val raw = args?.get("uri") as? String
        if (raw.isNullOrBlank()) {
            result.error("one_drive", "缺少 OneDrive 目录 URI", null)
            return null
        }
        return try {
            Uri.parse(raw)
        } catch (e: Exception) {
            result.error("one_drive", "OneDrive 目录 URI 无效：${e.message}", null)
            null
        }
    }

    private fun runTreeTask(result: MethodChannel.Result, block: () -> Any?) {
        Thread {
            try {
                val value = block()
                runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                runOnUiThread {
                    result.error("one_drive", e.message ?: "OneDrive 目录操作失败", null)
                }
            }
        }.start()
    }

    private fun hasPersistedRead(uri: Uri): Boolean = try {
        contentResolver.persistedUriPermissions.any { it.uri == uri && it.isReadPermission }
    } catch (_: Exception) {
        false
    }

    private fun hasPersistedWrite(uri: Uri): Boolean = try {
        contentResolver.persistedUriPermissions.any { it.uri == uri && it.isWritePermission }
    } catch (_: Exception) {
        false
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == REQUEST_PICK_BOOK_FOLDER) {
            val pending = pendingBookFolderPick
            pendingBookFolderPick = null
            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                pending?.success(null)
                return
            }
            val uri = data.data!!
            try {
                val readFlag = data.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION
                if (readFlag != 0) contentResolver.takePersistableUriPermission(uri, readFlag)
            } catch (_: Exception) {
                // 授权不持久化也能本次扫描，忽略
            }
            pending?.success(uri.toString())
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_PICK_TREE) return
        val pending = pendingTreePick
        pendingTreePick = null
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            pending?.success(null)
            return
        }
        val uri = data.data!!
        try {
            val takeFlags = data.flags and (
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                )
            if (takeFlags != 0) {
                contentResolver.takePersistableUriPermission(uri, takeFlags)
            }
            pending?.success(
                mapOf(
                    "uri" to uri.toString(),
                    "label" to oneDriveTree.displayName(uri),
                    "writable" to (oneDriveTree.hasWritePermission(uri) || hasPersistedWrite(uri)),
                ),
            )
        } catch (e: Exception) {
            pending?.error("one_drive", "无法保存 OneDrive 授权：${e.message}", null)
        }
    }

    private fun pdfPageCount(path: String): Int {
        val fd = ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)
        try {
            val renderer = PdfRenderer(fd)
            try {
                return renderer.pageCount
            } finally {
                renderer.close()
            }
        } finally {
            fd.close()
        }
    }

    /** 渲染指定页为 PNG；宽固定，高度按原比例，返回输出路径 */
    private fun renderPdfPage(path: String, page: Int, width: Int, out: String): String {
        val fd = ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)
        try {
            val renderer = PdfRenderer(fd)
            try {
                val index = page.coerceIn(0, renderer.pageCount - 1)
                renderer.openPage(index).use { p ->
                    val w = width.coerceIn(320, 2400)
                    val h = (w.toFloat() * p.height / p.width).toInt().coerceAtLeast(1)
                    val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                    bitmap.eraseColor(android.graphics.Color.WHITE)
                    p.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    val target = File(out)
                    target.parentFile?.mkdirs()
                    FileOutputStream(target).use { stream ->
                        bitmap.compress(Bitmap.CompressFormat.PNG, 92, stream)
                    }
                    bitmap.recycle()
                }
                return out
            } finally {
                renderer.close()
            }
        } finally {
            fd.close()
        }
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {        super.onCreate(savedInstanceState)
        handleIntent(intent)
        requestHighRefreshRate()
    }

    override fun onResume() {
        super.onResume()
        requestHighRefreshRate()
    }

    /** 锁定屏幕最高刷新率（如 120Hz），避免系统把应用降到 60Hz 导致不满帧。 */
    private fun requestHighRefreshRate() {
        try {
            val display = if (android.os.Build.VERSION.SDK_INT >= 30) {
                display
            } else {
                @Suppress("DEPRECATION")
                windowManager.defaultDisplay
            } ?: return
            val best = display.supportedModes.maxByOrNull { it.refreshRate } ?: return
            val attrs = window.attributes
            if (attrs.preferredDisplayModeId != best.modeId) {
                attrs.preferredDisplayModeId = best.modeId
                window.attributes = attrs
            }
        } catch (_: Exception) {
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(intent: Intent?) {
        if (intent == null) return
        if (intent.action != Intent.ACTION_VIEW) return
        val uri: Uri = intent.data ?: return
        if (uri.scheme == "danqingreader") {
            // 微软登录回跳：只记录完整 URL，交给 Dart 侧解析 code / state。
            pendingAuthRedirect = uri.toString()
            return
        }
        val path = copyToCache(uri) ?: return
        if (dartReady) {
            openChannel?.invokeMethod("openFile", path)
        } else {
            pendingPath = path
        }
    }

    /** 把外部 content:// 或 file:// 文件复制到缓存目录，返回真实文件路径 */
    private fun copyToCache(uri: Uri): String? {
        return try {
            val name = queryDisplayName(uri) ?: uri.lastPathSegment ?: "external_book"
            val fileName = withBookExtension(uri, name)
            val dir = File(cacheDir, "opened")
            if (!dir.exists()) dir.mkdirs()
            val target = File(dir, fileName.replace(Regex("[\\\\/:*?\"<>|]"), "_"))
            if (target.exists()) target.delete()
            when (uri.scheme) {
                "content" -> {
                    contentResolver.openInputStream(uri)?.use { input ->
                        target.outputStream().use { output -> input.copyTo(output) }
                    } ?: return null
                }
                "file" -> {
                    val source = File(uri.path ?: return null)
                    if (!source.exists()) return null
                    source.copyTo(target, overwrite = true)
                }
                else -> return null
            }
            target.absolutePath
        } catch (e: Exception) {
            null
        }
    }

    /** 阅读页开启音量翻页时，把音量键吃掉并转发给 Dart；长按不连翻，避免一次翻好几页。 */
    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (volumePagingEnabled &&
            (keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)
        ) {
            if (event == null || event.repeatCount == 0) {
                val dir = if (keyCode == KeyEvent.KEYCODE_VOLUME_UP) "up" else "down"
                volumeChannel?.invokeMethod("volumeKey", dir)
            }
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent?): Boolean {
        if (volumePagingEnabled &&
            (keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)
        ) {
            return true
        }
        return super.onKeyUp(keyCode, event)
    }

    private fun withBookExtension(uri: Uri, name: String): String {
        val supported = Regex("\\.(txt|md|epub|mobi|azw3|azw|pdf|docx|odt|fb2|rtf|html?)$", RegexOption.IGNORE_CASE)
        if (supported.containsMatchIn(name)) return name
        // 显示名可能被系统去掉扩展名，先从 uri 里捞一次原始文件名
        val fromUri = supported.find(uri.lastPathSegment ?: "")?.value
        if (fromUri != null) return name + fromUri.lowercase()
        val extension = when (contentResolver.getType(uri)) {
            "application/epub+zip" -> ".epub"
            "application/x-mobipocket-ebook" -> ".mobi"
            "application/vnd.amazon.ebook" -> ".azw3"
            "application/pdf" -> ".pdf"
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document" -> ".docx"
            "application/vnd.oasis.opendocument.text" -> ".odt"
            "application/x-fictionbook" -> ".fb2"
            "application/rtf" -> ".rtf"
            "text/html" -> ".html"
            "text/markdown" -> ".md"
            // text/plain 里既有 txt 也有 md：看一眼内容开头再决定
            "text/plain" -> if (looksLikeMarkdown(uri)) ".md" else ".txt"
            else -> ""
        }
        return name + extension
    }

    /// 读文件头几百字节，判断是不是 Markdown（标题 / 围栏 / 图片语法）。
    private fun looksLikeMarkdown(uri: Uri): Boolean {
        return try {
            val head = contentResolver.openInputStream(uri)?.use { input ->
                val buf = ByteArray(2048)
                val n = input.read(buf)
                if (n > 0) String(buf, 0, n, Charsets.UTF_8) else ""
            } ?: return false
            val text = head
            var headings = 0
            var markers = 0
            for (line in text.split("\n")) {
                val t = line.trim()
                if (Regex("^#{1,6}\\s+\\S").containsMatchIn(t)) headings++
                if (Regex("^!\\[[^\\]]*\\]\\([^)]+\\)").containsMatchIn(t)) markers++
                if (t.startsWith("```") || t.startsWith("> ")) markers++
            }
            headings >= 2 || (headings >= 1 && markers >= 1)
        } catch (e: Exception) {
            false
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            }
        } catch (e: Exception) {
            null
        }
    }
}
