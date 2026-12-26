package ai.suilian.suilian_ai

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class UpdateApkVerifierTest {
    private data class UpgradeCase(
        val label: String,
        val installedVersionCode: Long,
        val candidateVersionCode: Long,
        val expectedFilenameVersionCode: Long,
        val supportsArm64Abi: Boolean = false,
    )

    private fun assertUpgrades(cases: List<UpgradeCase>, expected: Boolean) {
        for (case in cases) {
            val actual = UpdateApkVerifier.validateVersionUpgrade(
                installedVersionCode = case.installedVersionCode,
                candidateVersionCode = case.candidateVersionCode,
                expectedFilenameVersionCode = case.expectedFilenameVersionCode,
                supportsArm64Abi = case.supportsArm64Abi,
            )
            assertEquals(case.label, expected, actual)
        }
    }

    @Test
    fun legacyUniversalToArm64Migration_succeedsWhenDeviceSupportsArm64() {
        val cases = listOf(
            UpgradeCase("universal 7 -> arm64 2011 with matching raw filename", 7L, 2011L, 2011L, supportsArm64Abi = true),
            UpgradeCase("lower boundary raw 1 -> arm64 2002", 1L, 2002L, 2002L, supportsArm64Abi = true),
            UpgradeCase("upper boundary raw 998 -> arm64 2999", 998L, 2999L, 2999L, supportsArm64Abi = true),
        )

        assertUpgrades(cases, expected = true)
    }

    @Test
    fun legacyUniversalToArm64Migration_rejectedWhenArm64NotSupported() {
        assertFalse(
            "Default supportsArm64Abi=false must reject 7 -> 2011",
            UpdateApkVerifier.validateVersionUpgrade(
                installedVersionCode = 7L,
                candidateVersionCode = 2011L,
                expectedFilenameVersionCode = 2011L,
            ),
        )

        val cases = listOf(
            UpgradeCase("7 -> 2011 without arm64", 7L, 2011L, 2011L, supportsArm64Abi = false),
            UpgradeCase("1 -> 2002 without arm64", 1L, 2002L, 2002L, supportsArm64Abi = false),
            UpgradeCase("998 -> 2999 without arm64", 998L, 2999L, 2999L, supportsArm64Abi = false),
        )

        assertUpgrades(cases, expected = false)
    }

    @Test
    fun sameLogicalBuild_rejectedAcrossSameLaneAndLegacyMigration() {
        val cases = listOf(
            // Legacy RAW -> ARM64 with identical logical build must fail even when raw code increases.
            UpgradeCase("raw 7 -> arm64 2007", 7L, 2007L, 2007L, supportsArm64Abi = true),
            UpgradeCase("raw 1 -> arm64 2001", 1L, 2001L, 2001L, supportsArm64Abi = true),
            UpgradeCase("raw 999 -> arm64 2999", 999L, 2999L, 2999L, supportsArm64Abi = true),
            // Same-lane identical version codes across every ABI lane.
            UpgradeCase("raw 7 -> 7", 7L, 7L, 7L),
            UpgradeCase("high raw 5000 -> 5000", 5000L, 5000L, 5000L),
            UpgradeCase("v7a 1011 -> 1011 raw filename", 1011L, 1011L, 1011L),
            UpgradeCase("v7a 1011 -> 1011 logical filename", 1011L, 1011L, 11L),
            UpgradeCase("arm64 2011 -> 2011 raw filename", 2011L, 2011L, 2011L, supportsArm64Abi = true),
            UpgradeCase("arm64 2011 -> 2011 logical filename", 2011L, 2011L, 11L, supportsArm64Abi = true),
            UpgradeCase("x86 3011 -> 3011", 3011L, 3011L, 3011L),
            UpgradeCase("x86_64 4011 -> 4011", 4011L, 4011L, 4011L),
        )

        assertUpgrades(cases, expected = false)
    }

    @Test
    fun downgrades_rejectedForRawAndLogicalVersionCodes() {
        val cases = listOf(
            // Same-lane raw and logical downgrades.
            UpgradeCase("raw 8 -> 7", 8L, 7L, 7L),
            UpgradeCase("high raw 5001 -> 5000", 5001L, 5000L, 5000L),
            UpgradeCase("v7a 1011 -> 1010", 1011L, 1010L, 1010L),
            UpgradeCase("arm64 2011 -> 2010 raw filename", 2011L, 2010L, 2010L, supportsArm64Abi = true),
            UpgradeCase("arm64 2011 -> 2010 logical filename", 2011L, 2010L, 10L, supportsArm64Abi = true),
            UpgradeCase("x86 3011 -> 3010", 3011L, 3010L, 3010L),
            UpgradeCase("x86_64 4011 -> 4010", 4011L, 4010L, 4010L),
            // Legacy RAW -> ARM64 logical downgrades despite higher raw versionCode.
            UpgradeCase("raw 7 -> arm64 2006", 7L, 2006L, 2006L, supportsArm64Abi = true),
            UpgradeCase("raw 7 -> arm64 2000", 7L, 2000L, 2000L, supportsArm64Abi = true),
            UpgradeCase("raw 999 -> arm64 2011", 999L, 2011L, 2011L, supportsArm64Abi = true),
            // Reverse lane downgrades.
            UpgradeCase("arm64 2011 -> raw 12", 2011L, 12L, 12L, supportsArm64Abi = true),
            UpgradeCase("arm64 2011 -> v7a 1012", 2011L, 1012L, 1012L, supportsArm64Abi = true),
        )

        assertUpgrades(cases, expected = false)
    }

    @Test
    fun forgedOrMismatchedFilenameVersionCode_rejected() {
        val cases = listOf(
            // Legacy RAW -> ARM64 migration strictly requires raw candidate versionCode in filename.
            UpgradeCase("migration 7 -> 2011 rejects logical filename 11", 7L, 2011L, 11L, supportsArm64Abi = true),
            UpgradeCase("migration 7 -> 2011 rejects wrong raw filename 2012", 7L, 2011L, 2012L, supportsArm64Abi = true),
            UpgradeCase("migration 7 -> 2011 rejects installed filename 7", 7L, 2011L, 7L, supportsArm64Abi = true),
            UpgradeCase("migration 7 -> 2011 rejects cross-lane filename 1011", 7L, 2011L, 1011L, supportsArm64Abi = true),
            // Same-lane RAW requires exact raw filename match.
            UpgradeCase("raw 7 -> 8 rejects arm64 filename 2008", 7L, 8L, 2008L),
            UpgradeCase("raw 7 -> 8 rejects forged filename 9", 7L, 8L, 9L),
            UpgradeCase("high raw 5000 -> 5001 rejects low filename 1", 5000L, 5001L, 1L),
            UpgradeCase("high raw 5000 -> 5001 rejects forged filename 5002", 5000L, 5001L, 5002L),
            // Same-lane split APKs reject forged raw, forged logical, or cross-lane filenames.
            UpgradeCase("v7a 1007 -> 1011 rejects arm64 filename 2011", 1007L, 1011L, 2011L),
            UpgradeCase("v7a 1007 -> 1011 rejects forged logical filename 12", 1007L, 1011L, 12L),
            UpgradeCase("arm64 2007 -> 2011 rejects forged raw filename 2012", 2007L, 2011L, 2012L, supportsArm64Abi = true),
            UpgradeCase("arm64 2007 -> 2011 rejects installed filename 2007", 2007L, 2011L, 2007L, supportsArm64Abi = true),
            UpgradeCase("arm64 2007 -> 2011 rejects forged logical filename 10", 2007L, 2011L, 10L, supportsArm64Abi = true),
            UpgradeCase("arm64 2007 -> 2011 rejects v7a filename 1011", 2007L, 2011L, 1011L, supportsArm64Abi = true),
            UpgradeCase("x86 3007 -> 3011 rejects x86_64 filename 4011", 3007L, 3011L, 4011L),
            UpgradeCase("x86_64 4007 -> 4011 rejects arm64 filename 2011", 4007L, 4011L, 2011L),
        )

        assertUpgrades(cases, expected = false)
    }

    @Test
    fun crossAbiUpgrades_rejectedExceptLegacyRawToArm64() {
        val cases = listOf(
            // Legacy RAW -> non-ARM64 split lanes are always rejected.
            UpgradeCase("raw 7 -> v7a 1011 (arm64=false)", 7L, 1011L, 1011L, supportsArm64Abi = false),
            UpgradeCase("raw 7 -> v7a 1011 (arm64=true)", 7L, 1011L, 1011L, supportsArm64Abi = true),
            UpgradeCase("raw 7 -> v7a 1011 logical filename", 7L, 1011L, 11L, supportsArm64Abi = true),
            UpgradeCase("raw 7 -> x86 3011 (arm64=true)", 7L, 3011L, 3011L, supportsArm64Abi = true),
            UpgradeCase("raw 7 -> x86_64 4011 (arm64=true)", 7L, 4011L, 4011L, supportsArm64Abi = true),
            // Split -> different split lanes are rejected even with strictly increasing raw and logical builds.
            UpgradeCase("v7a 1007 -> arm64 2011 (arm64=true)", 1007L, 2011L, 2011L, supportsArm64Abi = true),
            UpgradeCase("v7a 1007 -> arm64 2011 logical filename", 1007L, 2011L, 11L, supportsArm64Abi = true),
            UpgradeCase("v7a 1007 -> x86 3011", 1007L, 3011L, 3011L, supportsArm64Abi = true),
            UpgradeCase("v7a 1007 -> x86_64 4011", 1007L, 4011L, 4011L, supportsArm64Abi = true),
            UpgradeCase("arm64 2007 -> x86 3011", 2007L, 3011L, 3011L, supportsArm64Abi = true),
            UpgradeCase("arm64 2007 -> x86_64 4011", 2007L, 4011L, 4011L, supportsArm64Abi = true),
            UpgradeCase("x86 3007 -> x86_64 4011", 3007L, 4011L, 4011L, supportsArm64Abi = true),
            // Split -> high RAW (>= 5000) is still cross-ABI even though raw and logical both increase.
            UpgradeCase("v7a 1007 -> high raw 5011", 1007L, 5011L, 5011L, supportsArm64Abi = true),
            UpgradeCase("arm64 2007 -> high raw 5011", 2007L, 5011L, 5011L, supportsArm64Abi = true),
            UpgradeCase("x86 3007 -> high raw 5011", 3007L, 5011L, 5011L, supportsArm64Abi = true),
            UpgradeCase("x86_64 4007 -> high raw 5011", 4007L, 5011L, 5011L, supportsArm64Abi = true),
            // High RAW (>= 5000) -> ARM64 is not a legacy 1..999 build.
            UpgradeCase("high raw 5000 -> arm64 2011", 5000L, 2011L, 2011L, supportsArm64Abi = true),
        )

        assertUpgrades(cases, expected = false)
    }

    @Test
    fun sameLaneUpgrades_succeedAcrossAllLanesAndBoundaries() {
        val cases = listOf(
            // RAW lane (1..999 and >= 5000).
            UpgradeCase("raw 1 -> 2", 1L, 2L, 2L),
            UpgradeCase("raw 7 -> 11", 7L, 11L, 11L),
            UpgradeCase("raw 998 -> 999", 998L, 999L, 999L),
            UpgradeCase("raw 999 -> high raw 5000", 999L, 5000L, 5000L),
            UpgradeCase("high raw 5000 -> 5001", 5000L, 5001L, 5001L),
            // ARMEABI_V7A lane (1000..1999) with raw and logical filenames.
            UpgradeCase("v7a 1000 -> 1001 raw filename", 1000L, 1001L, 1001L),
            UpgradeCase("v7a 1000 -> 1001 logical filename", 1000L, 1001L, 1L),
            UpgradeCase("v7a 1007 -> 1011 raw filename", 1007L, 1011L, 1011L),
            UpgradeCase("v7a 1007 -> 1011 logical filename", 1007L, 1011L, 11L),
            UpgradeCase("v7a 1998 -> 1999 raw filename", 1998L, 1999L, 1999L),
            UpgradeCase("v7a 1998 -> 1999 logical filename", 1998L, 1999L, 999L),
            // ARM64_V8A lane (2000..2999) with raw and logical filenames (independent of supportsArm64Abi).
            UpgradeCase("arm64 2000 -> 2001 raw filename", 2000L, 2001L, 2001L, supportsArm64Abi = true),
            UpgradeCase("arm64 2000 -> 2001 logical filename", 2000L, 2001L, 1L, supportsArm64Abi = true),
            UpgradeCase("arm64 2007 -> 2011 raw filename (arm64=false)", 2007L, 2011L, 2011L, supportsArm64Abi = false),
            UpgradeCase("arm64 2007 -> 2011 raw filename (arm64=true)", 2007L, 2011L, 2011L, supportsArm64Abi = true),
            UpgradeCase("arm64 2007 -> 2011 logical filename", 2007L, 2011L, 11L, supportsArm64Abi = true),
            UpgradeCase("arm64 2998 -> 2999 raw filename", 2998L, 2999L, 2999L, supportsArm64Abi = true),
            UpgradeCase("arm64 2998 -> 2999 logical filename", 2998L, 2999L, 999L, supportsArm64Abi = true),
            // X86 lane (3000..3999).
            UpgradeCase("x86 3000 -> 3001 raw filename", 3000L, 3001L, 3001L),
            UpgradeCase("x86 3007 -> 3011 logical filename", 3007L, 3011L, 11L),
            UpgradeCase("x86 3998 -> 3999 logical filename", 3998L, 3999L, 999L),
            // X86_64 lane (4000..4999).
            UpgradeCase("x86_64 4000 -> 4001 raw filename", 4000L, 4001L, 4001L),
            UpgradeCase("x86_64 4007 -> 4011 raw filename", 4007L, 4011L, 4011L),
            UpgradeCase("x86_64 4007 -> 4011 logical filename", 4007L, 4011L, 11L),
            UpgradeCase("x86_64 4998 -> 4999 logical filename", 4998L, 4999L, 999L),
        )

        assertUpgrades(cases, expected = true)
    }

    @Test
    fun invalidInputsAndLaneBoundaryCrossings_rejected() {
        val cases = listOf(
            // Non-positive version codes and filename version codes.
            UpgradeCase("installed=0", 0L, 2011L, 2011L, supportsArm64Abi = true),
            UpgradeCase("installed=-1", -1L, 2011L, 2011L, supportsArm64Abi = true),
            UpgradeCase("candidate=0", 7L, 0L, 2011L, supportsArm64Abi = true),
            UpgradeCase("candidate=-5", 7L, -5L, 2011L, supportsArm64Abi = true),
            UpgradeCase("filename=0", 7L, 2011L, 0L, supportsArm64Abi = true),
            UpgradeCase("filename=-2011", 7L, 2011L, -2011L, supportsArm64Abi = true),
            // Adjacent lane boundary steps are never valid upgrades.
            UpgradeCase("999 -> 1000 (RAW -> v7a)", 999L, 1000L, 1000L, supportsArm64Abi = true),
            UpgradeCase("1999 -> 2000 (v7a -> arm64)", 1999L, 2000L, 2000L, supportsArm64Abi = true),
            UpgradeCase("2999 -> 3000 (arm64 -> x86)", 2999L, 3000L, 3000L, supportsArm64Abi = true),
            UpgradeCase("3999 -> 4000 (x86 -> x86_64)", 3999L, 4000L, 4000L, supportsArm64Abi = true),
            UpgradeCase("4999 -> 5000 (x86_64 -> RAW)", 4999L, 5000L, 5000L, supportsArm64Abi = true),
        )

        assertUpgrades(cases, expected = false)
    }

    @Test
    fun filenameVersionParsing_matchesUpgradeConvention() {
        val validNames: List<Pair<String, Long?>> = listOf(
            "FitRelay-1.apk" to 1L,
            "FitRelay-11.apk" to 11L,
            "FitRelay-2011.apk" to 2011L,
            "FitRelay-5001.apk" to 5001L,
        )
        for ((name, expected) in validNames) {
            assertEquals("Expected parsed code for $name", expected, UpdateApkVerifier.parseApkFilenameVersionCode(name))
        }

        val invalidNames = listOf(
            "",
            "FitRelay-0.apk",
            "FitRelay-02011.apk",
            "FitRelay--1.apk",
            "FitRelay-latest.apk",
            "Other-2011.apk",
            "FitRelay-2011.apk.tmp",
            "../FitRelay-2011.apk",
        )
        for (name in invalidNames) {
            assertNull("Expected null for invalid filename $name", UpdateApkVerifier.parseApkFilenameVersionCode(name))
        }

        val parsedMigrationCode = requireNotNull(UpdateApkVerifier.parseApkFilenameVersionCode("FitRelay-2011.apk"))
        assertTrue(
            "Parsed FitRelay-2011.apk should pass 7 -> 2011 migration on ARM64",
            UpdateApkVerifier.validateVersionUpgrade(
                installedVersionCode = 7L,
                candidateVersionCode = 2011L,
                expectedFilenameVersionCode = parsedMigrationCode,
                supportsArm64Abi = true,
            ),
        )
    }
}
