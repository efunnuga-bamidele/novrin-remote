package org.novrin.remote.ui

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import org.novrin.remote.core.PairLink
import org.novrin.remote.model.Pairing
import org.novrin.remote.ui.look.*

private val String.isLink get() = trim().startsWith("novrinremote:", ignoreCase = true)

/** A link holds the code, and the code is never written down: only an address outlives the screen, and no text with a link anywhere in it. */
private val AddressSaver = Saver<String, String>(save = { t -> t.takeUnless { it.contains("novrinremote:", ignoreCase = true) } }, restore = { it })

/** The address and code, or the link, that the other computer shows. The model pairs, so that it goes on without this form. */
@Composable
fun PairForm(prefilled: String, pairing: Pairing?, actions: RemoteActions) = Column(Modifier.widthIn(max = 440.dp), Arrangement.spacedBy(14.dp)) {
    val hasCamera = LocalContext.current.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
    var address by rememberSaveable(stateSaver = AddressSaver) { mutableStateOf(prefilled) }
    var code by remember { mutableStateOf("") }
    val keyboard = LocalSoftwareKeyboardController.current
    val isLink = address.isLink
    val isBusy = pairing?.isGoing == true
    val isReady = !isBusy && address.isNotBlank() && (isLink || code.isNotBlank())
    val pair = { if (isReady) { keyboard?.hide(); if (isLink) actions.pairLink(address) else actions.pair(address, code) } }

    if (hasCamera) ScanButton(!isBusy, actions.ask)
    Field(
        "Address or link", "192.168.1.10", address, { address = it }, isBusy,
        KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri, imeAction = if (isLink) ImeAction.Go else ImeAction.Next), pair,
    )
    if (isLink) PairLink.parse(address)?.let { Note("This link is for the computer at ${it.address.label}.") }
    else Field(
        "Code", "ABCDE-FGHJK", code, { code = it }, isBusy,
        KeyboardOptions(KeyboardCapitalization.Characters, autoCorrectEnabled = false, KeyboardType.Ascii, ImeAction.Go), pair,
    )
    pairing?.problem?.takeIf { !pairing.fromLink }?.let { Trouble(it) }
    if (isBusy && !pairing.fromLink) Note("Asking the computer", Modifier.semantics { liveRegion = LiveRegionMode.Polite })
    Chip("Pair", pair, enabled = isReady)
}

@Composable
fun Field(title: String, example: String, text: String, change: (String) -> Unit, isBusy: Boolean, keys: KeyboardOptions, done: () -> Unit) =
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(title, Modifier.clearAndSetSemantics {}, style = NovrinType.BodyStrong)
        val shape = RoundedCornerShape(NovrinRadii.Button)
        BasicTextField(
            text, change, Modifier.fillMaxWidth().semantics { contentDescription = title }, readOnly = isBusy,
            textStyle = NovrinType.BodyStrong.copy(color = NovrinColors.Text), keyboardOptions = keys, keyboardActions = KeyboardActions(onGo = { done() }),
            singleLine = true, cursorBrush = SolidColor(NovrinColors.Text),
        ) { input ->
            Box(
                Modifier.heightIn(min = 48.dp).background(Color.Black.copy(alpha = .28f), shape).border(1.dp, Color.White.copy(alpha = .3f), shape).padding(horizontal = 12.dp, vertical = 10.dp),
                Alignment.CenterStart,
            ) {
                if (text.isEmpty()) Text(example, color = NovrinColors.Text3, style = NovrinType.Body)
                input()
            }
        }
    }

/** Reads a QR code with the camera, which is asked for only here. What it says is asked about like any other link. */
@Composable
private fun ScanButton(enabled: Boolean, ask: (String) -> Unit) {
    val context = LocalContext.current
    val mayUseCamera = { ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED }
    var isRefused by rememberSaveable { mutableStateOf(false) }
    val scanner = rememberLauncherForActivityResult(ScanContract()) { result -> result.contents?.let(ask) }
    val scan = {
        scanner.launch(
            ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE).setPrompt("Point the camera at the QR code of your computer").setBeepEnabled(false).setOrientationLocked(false),
        )
    }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { given -> isRefused = !given; if (given) scan() }
    // People come back from the settings of the app
    LifecycleResumeEffect(Unit) {
        if (mayUseCamera()) isRefused = false
        onPauseOrDispose {}
    }
    Chip("Scan the QR code", { if (mayUseCamera()) scan() else permission.launch(Manifest.permission.CAMERA) }, enabled = enabled)
    if (isRefused) {
        Trouble("This app may not use the camera, so it cannot read the QR code. Allow the camera in the settings of the app, or type the address and the code.")
        Chip("Open the settings of the app", {
            context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)))
        })
    }
}
