package com.aitjcize.espframe

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiNetworkSuggestion
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.TimeZone

class MainActivity : FlutterActivity() {
    private var pendingSave: MethodChannel.Result? = null
    // Watches WiFi networks while bound, to follow a network Android
    // replaced (a hotspot that dropped and came back)
    private var wifiWatch: ConnectivityManager.NetworkCallback? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "espframe/timezone")
            .setMethodCallHandler { _, result -> result.success(TimeZone.getDefault().id) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "espframe/wifi")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveNetwork" -> saveNetwork(
                        call.argument<String>("ssid")!!,
                        call.argument<String>("password"),
                        result,
                    )
                    "bindToWifi" -> result.success(bindToWifi(call.argument<Boolean>("wifiOnly")!!))
                    "isBound" -> result.success(
                        (getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager)
                            .boundNetworkForProcess != null,
                    )
                    "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                    else -> result.notImplemented()
                }
            }
    }

    // The watch would outlive this activity and keep moving the process's
    // binding; a new activity starts unbound
    override fun onDestroy() {
        bindToWifi(false)
        super.onDestroy()
    }

    // Sends the app's traffic over the frame's hotspot (it has no internet, so
    // it isn't the default network), or the default network again. Nothing
    // is left waiting when the hotspot isn't up.
    private fun bindToWifi(wifiOnly: Boolean): Boolean {
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        if (!wifiOnly) {
            wifiWatch?.let { manager.unregisterNetworkCallback(it) }
            wifiWatch = null
            return manager.bindProcessToNetwork(null)
        }
        if (wifiWatch == null) {
            val watch = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    bindToCurrentWifi(manager)
                }

                override fun onLost(network: Network) {
                    if (manager.boundNetworkForProcess == network) bindToCurrentWifi(manager)
                }

                // Android's internet check may finish later and tell the frame's
                // network from a home one on the same subnet: picked again
                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                    bindToCurrentWifi(manager)
                }

                // A network's address may arrive after it is available, and may make
                // it the frame's in place of the one bound (a home network on the
                // same subnet): picked again
                override fun onLinkPropertiesChanged(network: Network, link: LinkProperties) {
                    bindToCurrentWifi(manager)
                }
            }
            manager.registerNetworkCallback(
                NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(),
                watch,
            )
            wifiWatch = watch
        }
        return bindToCurrentWifi(manager)
    }

    private fun bindToCurrentWifi(manager: ConnectivityManager): Boolean {
        @Suppress("DEPRECATION")
        val wifi = manager.allNetworks.filter {
            manager.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
        }
        val network = FrameNetwork.pick(wifi.map { network ->
            FrameNetwork.Candidate(
                network,
                manager.getLinkProperties(network)?.linkAddresses
                    ?.mapNotNull { it.address.hostAddress } ?: emptyList(),
                manager.getNetworkCapabilities(network)
                    ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true,
            )
        })
        return manager.bindProcessToNetwork(network) && network != null
    }

    // Asks Android to save a network (Android 11+). Android shows its prompt
    // only to an app waiting for the answer, hence startActivityForResult.
    private fun saveNetwork(ssid: String, password: String?, result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || pendingSave != null) {
            result.success(false)
            return
        }
        val suggestion = WifiNetworkSuggestion.Builder().setSsid(ssid)
        if (!password.isNullOrEmpty()) suggestion.setWpa2Passphrase(password)
        val intent = Intent(Settings.ACTION_WIFI_ADD_NETWORKS).putParcelableArrayListExtra(
            Settings.EXTRA_WIFI_NETWORK_LIST,
            arrayListOf(suggestion.build()),
        )
        pendingSave = result
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, SAVE_NETWORK_REQUEST)
        } catch (e: Exception) {
            pendingSave = null
            result.success(false)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != SAVE_NETWORK_REQUEST) return
        val codes = data?.getIntegerArrayListExtra(Settings.EXTRA_WIFI_NETWORK_RESULT_LIST)
        val saved = resultCode == RESULT_OK && codes != null && codes.all {
            it == Settings.ADD_WIFI_RESULT_SUCCESS || it == Settings.ADD_WIFI_RESULT_ALREADY_EXISTS
        }
        pendingSave?.success(saved)
        pendingSave = null
    }

    companion object {
        private const val SAVE_NETWORK_REQUEST = 4290
    }
}
