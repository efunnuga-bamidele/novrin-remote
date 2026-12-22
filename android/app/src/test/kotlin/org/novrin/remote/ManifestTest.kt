package org.novrin.remote

import android.content.pm.ApplicationInfo
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** The merged manifest, as Android reads it. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ManifestTest {
    private val flags = RuntimeEnvironment.getApplication().applicationInfo.flags

    @Test fun `nothing is backed up`() = assertEquals(0, flags and ApplicationInfo.FLAG_ALLOW_BACKUP)

    @Test fun `no plain HTTP`() = assertEquals(0, flags and ApplicationInfo.FLAG_USES_CLEARTEXT_TRAFFIC)
}
