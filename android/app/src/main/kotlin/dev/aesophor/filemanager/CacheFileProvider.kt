package dev.aesophor.filemanager

import androidx.core.content.FileProvider

/** Serves cached copies of network files to other apps (own class: no clash with plugins' FileProviders). */
class CacheFileProvider : FileProvider()
