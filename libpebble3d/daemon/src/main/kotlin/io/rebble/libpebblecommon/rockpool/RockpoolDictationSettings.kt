/* SPDX-License-Identifier: Apache-2.0 */
package io.rebble.libpebblecommon.rockpool

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

internal class RockpoolDictationSettings(private val settings: RockpoolSettings) {
    private val current = MutableStateFlow(settings.getBool("dictation.enabled", true))
    val enabled: StateFlow<Boolean> = current.asStateFlow()

    @Synchronized
    fun setEnabled(enabled: Boolean): Boolean {
        if (!settings.setChecked("dictation.enabled", enabled.toString())) return false
        current.value = enabled
        return true
    }
}
