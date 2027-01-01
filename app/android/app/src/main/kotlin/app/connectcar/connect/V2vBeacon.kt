package app.connectcar.connect

import android.annotation.SuppressLint
import android.bluetooth.BluetoothManager
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.AdvertisingSet
import android.bluetooth.le.AdvertisingSetCallback
import android.bluetooth.le.AdvertisingSetParameters
import android.bluetooth.le.BluetoothLeAdvertiser
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper

/**
 * Car to car with no internet: one Bluetooth LE broadcast whose contents change
 * (lib/services/v2v_radio.dart). The radio is looked up afresh each time it is
 * needed, because it doesn't exist while Bluetooth is off, and it goes away when
 * Bluetooth is switched off during a drive.
 */
@SuppressLint("MissingPermission") // asked for in Dart before the first call
class V2vBeacon(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private var radio: BluetoothLeAdvertiser? = null
    private var set: AdvertisingSet? = null
    private var setCallback: AdvertisingSetCallback? = null
    private var oldCallback: AdvertiseCallback? = null

    private fun adapter() = context.getSystemService(BluetoothManager::class.java)?.adapter

    private fun data(company: Int, frame: ByteArray) = AdvertiseData.Builder().addManufacturerData(company, frame).build()

    /** Answers once: null when it is on the air, else what went wrong. */
    fun say(company: Int, frame: ByteArray, answer: (String?) -> Unit) {
        if (adapter()?.isEnabled != true) {
            forget()
            return answer("bluetooth is off")
        }
        val running = set
        if (running != null) {
            // Changes what is being sent without a gap.
            running.setAdvertisingData(data(company, frame))
            return answer(null)
        }
        stop()
        val r = adapter()?.bluetoothLeAdvertiser ?: return answer("this phone can't broadcast")
        radio = r
        var answered = false
        fun once(error: String?) = main.post {
            if (!answered) {
                answered = true
                answer(error)
            }
        }
        if (Build.VERSION.SDK_INT >= 26) {
            val cb = object : AdvertisingSetCallback() {
                override fun onAdvertisingSetStarted(s: AdvertisingSet?, txPower: Int, status: Int) {
                    main.post { if (setCallback === this && status == ADVERTISE_SUCCESS) set = s else if (setCallback === this) setCallback = null }
                    once(if (status == ADVERTISE_SUCCESS) null else "broadcast refused ($status)")
                }

                override fun onAdvertisingSetStopped(s: AdvertisingSet?) {
                    main.post { if (setCallback === this) forget() }
                }

                override fun onAdvertisingDataSet(s: AdvertisingSet?, status: Int) {
                    // The next frame starts over.
                    if (status != ADVERTISE_SUCCESS) main.post { if (setCallback === this) stop() }
                }
            }
            setCallback = cb
            val p = AdvertisingSetParameters.Builder().setLegacyMode(true).setConnectable(false).setScannable(false)
                .setInterval(AdvertisingSetParameters.INTERVAL_LOW).setTxPowerLevel(AdvertisingSetParameters.TX_POWER_HIGH).build()
            r.startAdvertisingSet(p, data(company, frame), null, null, null, cb)
        } else {
            val cb = object : AdvertiseCallback() {
                override fun onStartSuccess(s: AdvertiseSettings?) { once(null) }
                override fun onStartFailure(code: Int) { once("broadcast refused ($code)") }
            }
            oldCallback = cb
            val s = AdvertiseSettings.Builder().setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
                .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_HIGH).setConnectable(false).build()
            r.startAdvertising(s, data(company, frame), cb)
        }
        main.postDelayed({ once("no answer from bluetooth") }, 3000)
    }

    fun stop() {
        try {
            if (adapter()?.isEnabled == true) {
                if (Build.VERSION.SDK_INT >= 26) setCallback?.let { radio?.stopAdvertisingSet(it) }
                oldCallback?.let { radio?.stopAdvertising(it) }
            }
        } catch (_: Exception) {
        }
        forget()
    }

    private fun forget() {
        set = null
        setCallback = null
        oldCallback = null
        radio = null
    }
}
