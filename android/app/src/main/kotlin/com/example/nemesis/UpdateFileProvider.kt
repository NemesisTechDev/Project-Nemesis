package com.example.nemesis

import androidx.core.content.FileProvider

/**
 * Shares only <files>/updates (res/xml/update_file_paths.xml) with the system
 * package installer. Its own subclass so it can never clash with a
 * FileProvider that a plugin declares.
 */
class UpdateFileProvider : FileProvider()
