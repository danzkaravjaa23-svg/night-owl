package com.nightowl.ub.night_owl_ub

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** Lends one chat file to the app that shows it (res/xml/chat_files.xml). */
class ChatFileProvider : FileProvider()

/**
 * Documents in chats (channel "night_owl/files"), the Android side of
 * NightOwlFiles in ios/Runner/NightOwlChatMedia.swift.
 *
 * - pick {extensions, maxBytes}: opens the phone's document picker and answers
 *   {path, name, size} of a copy in the app's cache, or null when the person
 *   backs out. A file over maxBytes is not copied: its path is empty.
 * - open {path}: shows the file in an app that can, such as a PDF reader.
 *   False when the phone has none; the caller then opens the link instead.
 */
class FilesChannel(private val activity: Activity) {
    private class Question(
        val result: MethodChannel.Result, val extensions: List<String>, val maxBytes: Long,
    )

    private val resolver = activity.applicationContext.contentResolver
    private val folder = File(activity.cacheDir, "files")
    private val main = Handler(Looper.getMainLooper())
    private val work = Executors.newSingleThreadExecutor()
    private var asking: Question? = null

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "pick" -> pick(
                    Question(
                        result,
                        call.argument<List<String>>("extensions") ?: listOf("pdf"),
                        call.argument<Number>("maxBytes")?.toLong() ?: Long.MAX_VALUE,
                    )
                )
                "open" -> open(call.argument<String>("path"), result)
                else -> result.notImplemented()
            }
        }
    }

    /** What the document picker answered; false when it was not ours. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val question = asking ?: return true
        asking = null
        val chosen = data?.data
        if (resultCode != Activity.RESULT_OK || chosen == null) {
            question.result.success(null)
            return true
        }
        work.execute {
            val answer = try {
                val file = copy(chosen, question);
                { question.result.success(file) }
            } catch (error: Exception) {
                { question.result.error("files", error.javaClass.simpleName, null) }
            }
            main.post(answer)
        }
        return true
    }

    fun close() {
        asking = null
        work.shutdownNow()
    }

    // ── Choose ──

    private fun pick(question: Question) {
        asking?.result?.success(null)
        asking = question
        val types = question.extensions.flatMap(::types).distinct().toTypedArray()
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(
                Intent(Intent.ACTION_OPEN_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    .setType("*/*")
                    .putExtra(Intent.EXTRA_MIME_TYPES, types),
                REQUEST_CODE,
            )
        } catch (_: Exception) {
            asking = null
            question.result.error("busy", "Cannot open the picker", null)
        }
    }

    private fun copy(source: Uri, question: Question): Map<String, Any> {
        sweep()
        var name = "file"
        var size = -1L
        resolver.query(
            source, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null,
        )?.use {
            if (it.moveToFirst()) {
                name = it.getString(0) ?: name
                if (!it.isNull(1)) size = it.getLong(1)
            }
        }
        name = named(name, resolver.getType(source), question.extensions)
        val tooLarge = { bytes: Long -> mapOf("path" to "", "name" to name, "size" to bytes) }
        if (size > question.maxBytes) return tooLarge(size)
        val file = place(name)
        try {
            val input = resolver.openInputStream(source)
                ?: throw FileNotFoundException(source.toString())
            var copied = 0L
            input.use { from ->
                file.outputStream().use { to ->
                    val buffer = ByteArray(256 * 1024)
                    while (true) {
                        val read = from.read(buffer)
                        if (read < 0) break
                        copied += read
                        // Not every app says beforehand how large a file is.
                        if (copied > question.maxBytes) break
                        to.write(buffer, 0, read)
                    }
                }
            }
            if (copied > question.maxBytes) {
                file.delete()
                return tooLarge(copied)
            }
            return mapOf("path" to file.path, "name" to name, "size" to copied)
        } catch (error: Throwable) {
            file.delete()
            throw error
        }
    }

    /** [name] with an ending the chat accepts; some apps leave it out. */
    private fun named(name: String, type: String?, extensions: List<String>): String {
        if (name.substringAfterLast('.', "").lowercase() in extensions) return name
        val known = extensions.firstOrNull { type != null && type in types(it) } ?: return name
        return "$name.$known"
    }

    /** What a file with this ending is called by the apps that keep files. */
    private fun types(extension: String): List<String> = when (extension) {
        "csv" -> listOf("text/csv", "text/comma-separated-values", "application/csv")
        "zip" -> listOf("application/zip", "application/x-zip-compressed", "application/x-zip")
        else -> listOfNotNull(
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension) ?: OTHER_TYPES[extension]
        )
    }

    // ── Show ──

    private fun open(path: String?, result: MethodChannel.Result) {
        val file = File(path.orEmpty())
        val type = types(file.extension.lowercase()).firstOrNull()
        if (type == null || !file.isFile) {
            result.success(false)
            return
        }
        work.execute {
            // Dart saved it in a new folder, from where it cannot be lent.
            val lent = try {
                place(file.name).also {
                    if (!file.renameTo(it)) file.copyTo(it)
                    file.delete()
                    file.parentFile?.delete()
                }
            } catch (_: Exception) {
                null
            }
            main.post { result.success(lent != null && show(lent, type)) }
        }
    }

    private fun show(file: File, type: String): Boolean = try {
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.files", file)
        activity.startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, type)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        )
        true
    } catch (_: Exception) {
        false
    }

    /** A file of this name in a folder of its own. */
    private fun place(name: String): File {
        val own = File(folder, UUID.randomUUID().toString())
        own.mkdirs()
        // A file name holds 255 bytes, and a letter can take three.
        return File(own, name.replace(Regex("[\\\\/\\x00-\\x1f]"), "_").takeLast(80))
    }

    /** Files that were sent, or looked at, an earlier day. */
    private fun sweep() {
        val dayAgo = System.currentTimeMillis() - TimeUnit.DAYS.toMillis(1)
        folder.listFiles()?.forEach { if (it.lastModified() < dayAgo) it.deleteRecursively() }
    }

    companion object {
        const val CHANNEL = "night_owl/files"
        private const val REQUEST_CODE = 0x4E46
        private const val OFFICE = "application/vnd.openxmlformats-officedocument"

        /** For phones whose own list does not know them. */
        private val OTHER_TYPES = mapOf(
            "pdf" to "application/pdf",
            "doc" to "application/msword",
            "docx" to "$OFFICE.wordprocessingml.document",
            "xls" to "application/vnd.ms-excel",
            "xlsx" to "$OFFICE.spreadsheetml.sheet",
            "ppt" to "application/vnd.ms-powerpoint",
            "pptx" to "$OFFICE.presentationml.presentation",
            "txt" to "text/plain",
        )
    }
}
