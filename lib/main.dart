// ============================================================
//  DEPREM ALARM SİSTEMİ — Flutter BLE Uygulaması v2.2
//  Sadece Telegram bildirimi
// ============================================================

import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String SERVICE_UUID       = "12345678-1234-1234-1234-123456789abc";
const String CHAR_SSID_UUID     = "12345678-1234-1234-1234-123456789ab1";
const String CHAR_PASS_UUID     = "12345678-1234-1234-1234-123456789ab2";
const String CHAR_STATUS_UUID   = "12345678-1234-1234-1234-123456789ab4";
const String CHAR_TELEGRAM_UUID = "12345678-1234-1234-1234-123456789ab5";

void main() => runApp(const DepremAlarmApp());

class DepremAlarmApp extends StatelessWidget {
  const DepremAlarmApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Deprem Alarm',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepOrange),
        useMaterial3: true,
      ),
      home: const AnaSayfa(),
    );
  }
}

class AnaSayfa extends StatefulWidget {
  const AnaSayfa({super.key});
  @override
  State<AnaSayfa> createState() => _AnaSayfaState();
}

class _AnaSayfaState extends State<AnaSayfa> {
  // BLE
  BluetoothDevice? _cihaz;
  bool _bagliMi  = false;
  bool _taramaMi = false;
  List<ScanResult> _bulunanlar = [];
  BluetoothCharacteristic? _charSSID;
  BluetoothCharacteristic? _charPass;
  BluetoothCharacteristic? _charStatus;
  BluetoothCharacteristic? _charTelegram;
  StreamSubscription? _statusAbonelik;
  StreamSubscription? _taramaAbonelik;

  // Form
  final _ssidCtrl     = TextEditingController();
  final _passCtrl     = TextEditingController();
  final _telegramCtrl = TextEditingController();
  bool  _sifrGoster   = false;

  // Durum
  String _durumMesaji = "Bağlı değil";
  String _wifiDurum   = "";
  String _sonAlarm    = "—";

  @override
  void initState() {
    super.initState();
    _kayitliAyarlariYukle();
    _izinleriIste();
  }

  Future<void> _izinleriIste() async {
    await [
      Permission.bluetooth,
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();
  }

  Future<void> _kayitliAyarlariYukle() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _ssidCtrl.text     = prefs.getString('ssid')     ?? '';
      _telegramCtrl.text = prefs.getString('telegram') ?? '';
    });
  }

  Future<void> _ayarlariKaydet() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('ssid',     _ssidCtrl.text);
    await prefs.setString('telegram', _telegramCtrl.text);
  }

  // ---- BLE TARA ----
  Future<void> _taramaBaslat() async {
    setState(() { _bulunanlar.clear(); _taramaMi = true; });

    FlutterBluePlus.startScan(
      timeout: const Duration(seconds: 10),
      withServices: [Guid(SERVICE_UUID)],
    );
    _taramaAbonelik = FlutterBluePlus.scanResults.listen((r) {
      setState(() => _bulunanlar = r);
    });
    await Future.delayed(const Duration(seconds: 10));
    FlutterBluePlus.stopScan();
    setState(() => _taramaMi = false);
  }

  // ---- BAĞLAN ----
  Future<void> _baglan(BluetoothDevice cihaz) async {
    try {
      await cihaz.connect(timeout: const Duration(seconds: 10));
      setState(() { _cihaz = cihaz; _bagliMi = true; _durumMesaji = "Bağlandı ✓"; });
      // Kayıtlı ayarlar varsa otomatik gönder
      await _baglanincaGonder();

      final servisler = await cihaz.discoverServices();
      for (var s in servisler) {
        if (s.uuid.toString().toLowerCase() == SERVICE_UUID.toLowerCase()) {
          for (var c in s.characteristics) {
            final u = c.uuid.toString().toLowerCase();
            if (u == CHAR_SSID_UUID.toLowerCase())     _charSSID     = c;
            if (u == CHAR_PASS_UUID.toLowerCase())     _charPass     = c;
            if (u == CHAR_STATUS_UUID.toLowerCase())   _charStatus   = c;
            if (u == CHAR_TELEGRAM_UUID.toLowerCase()) _charTelegram = c;
          }
        }
      }

      if (_charStatus != null) {
        await _charStatus!.setNotifyValue(true);
        _statusAbonelik = _charStatus!.lastValueStream.listen((d) {
          if (d.isEmpty) return;
          final msg = utf8.decode(d);
          setState(() {
            if (msg.startsWith("WiFi:")) {
              _wifiDurum = msg;
            } else if (msg.startsWith("DEPREM") || msg.startsWith("HAFIF")) {
              _sonAlarm   = "${_saatStr()} — $msg";
              _durumMesaji = msg;
            } else {
              _durumMesaji = msg;
            }
          });
        });
      }

      cihaz.connectionState.listen((s) {
        if (s == BluetoothConnectionState.disconnected) {
          setState(() { _bagliMi = false; _durumMesaji = "Bağlantı kesildi"; _wifiDurum = ""; });
          _statusAbonelik?.cancel();
        }
      });

    } catch (e) {
      setState(() => _durumMesaji = "Hata: $e");
    }
  }

  String _saatStr() {
    final n = DateTime.now();
    return "${n.hour.toString().padLeft(2,'0')}:${n.minute.toString().padLeft(2,'0')}";
  }

  // ---- AYARLARI GÖNDER ----
  Future<void> _ayarlariGonder() async {
    if (_ssidCtrl.text.isEmpty || _passCtrl.text.isEmpty) {
      _goster("WiFi adı ve şifresi zorunlu."); return;
    }
    if (_telegramCtrl.text.isEmpty) {
      _goster("Telegram Chat ID zorunlu."); return;
    }

    // Her zaman telefona kaydet
    await _ayarlariKaydet();

    if (!_bagliMi) {
      // Cihaz bağlı değil — sadece telefona kaydet
      _goster("Bilgiler kaydedildi. Cihaza bağlandığınızda otomatik gönderilecek.");
      return;
    }

    // Cihaz bağlıysa direkt gönder
    try {
      setState(() => _durumMesaji = "Gönderiliyor...");

      await _charSSID?.write(utf8.encode(_ssidCtrl.text));
      await Future.delayed(const Duration(milliseconds: 300));

      await _charPass?.write(utf8.encode(_passCtrl.text));
      await Future.delayed(const Duration(milliseconds: 300));

      await _charTelegram?.write(utf8.encode(_telegramCtrl.text));

      _goster("Ayarlar cihaza gönderildi! WiFi bağlanıyor...");
    } catch (e) {
      _goster("Gönderme hatası: $e");
    }
  }

  // ---- BAĞLANINCA OTOMATİK GÖNDER ----
  Future<void> _baglanincaGonder() async {
    final prefs = await SharedPreferences.getInstance();
    final ssid     = prefs.getString('ssid')     ?? '';
    final pass     = prefs.getString('pass')     ?? '';  
    final telegram = prefs.getString('telegram') ?? '';

    if (ssid.isEmpty || pass.isEmpty || telegram.isEmpty) return;

    try {
      await Future.delayed(const Duration(milliseconds: 500));
      await _charSSID?.write(utf8.encode(ssid));
      await Future.delayed(const Duration(milliseconds: 300));
      await _charPass?.write(utf8.encode(pass));
      await Future.delayed(const Duration(milliseconds: 300));
      await _charTelegram?.write(utf8.encode(telegram));
      _goster("Kayıtlı ayarlar cihaza gönderildi!");
    } catch (e) {
      _goster("Otomatik gönderme hatası: $e");
    }
  }

  void _goster(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 3)),
    );
  }

  @override
  void dispose() {
    _statusAbonelik?.cancel();
    _taramaAbonelik?.cancel();
    _ssidCtrl.dispose();
    _passCtrl.dispose();
    _telegramCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('🌍 Deprem Alarm'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _durumKarti(),
            const SizedBox(height: 12),
            _bleKarti(),
            const SizedBox(height: 12),
            _ayarlarKarti(),
            const SizedBox(height: 12),
            _telegramBilgiKarti(),
            const SizedBox(height: 12),
            _alarmKarti(),
          ],
        ),
      ),
    );
  }

  Widget _durumKarti() {
    Color   renk = _bagliMi ? Colors.green : Colors.grey;
    IconData ikon = _bagliMi ? Icons.bluetooth_connected : Icons.bluetooth_disabled;

    if (_sonAlarm.contains('DEPREM')) { renk = Colors.red;    ikon = Icons.warning_rounded; }
    else if (_sonAlarm.contains('HAFIF')) { renk = Colors.orange; ikon = Icons.warning_amber_rounded; }

    return Card(
      color: renk.withOpacity(0.1),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(ikon, color: renk, size: 28),
              const SizedBox(width: 10),
              Expanded(child: Text(_durumMesaji,
                style: TextStyle(fontSize: 15,
                    fontWeight: FontWeight.w600, color: renk))),
            ]),
            if (_wifiDurum.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(children: [
                Icon(
                  _wifiDurum.contains('OK') ? Icons.wifi : Icons.wifi_off,
                  size: 16,
                  color: _wifiDurum.contains('OK') ? Colors.blue : Colors.red,
                ),
                const SizedBox(width: 6),
                Text(_wifiDurum,
                  style: TextStyle(fontSize: 12,
                    color: _wifiDurum.contains('OK') ? Colors.blue : Colors.red)),
              ]),
            ],
          ],
        ),
      ),
    );
  }

  Widget _bleKarti() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Cihaz Bağlantısı',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: _taramaMi ? null : _taramaBaslat,
              icon: _taramaMi
                  ? const SizedBox(width: 18, height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.search),
              label: Text(_taramaMi ? 'Aranıyor...' : 'Deprem Cihazını Ara'),
            ),
            ..._bulunanlar.map((r) => Card(
              color: Colors.deepOrange.withOpacity(0.05),
              child: ListTile(
                leading: const Icon(Icons.sensors, color: Colors.deepOrange),
                title: Text(r.device.platformName.isEmpty
                    ? r.device.remoteId.toString()
                    : r.device.platformName,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('Sinyal: ${r.rssi} dBm'),
                trailing: ElevatedButton(
                  onPressed: () => _baglan(r.device),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.deepOrange,
                    foregroundColor: Colors.white,
                  ),
                  child: const Text('Bağlan'),
                ),
              ),
            )),
            if (_bagliMi)
              TextButton.icon(
                onPressed: () async {
                  await _cihaz?.disconnect();
                  setState(() { _bagliMi = false; _wifiDurum = ""; });
                },
                icon: const Icon(Icons.link_off, color: Colors.red),
                label: const Text('Bağlantıyı Kes',
                    style: TextStyle(color: Colors.red)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _ayarlarKarti() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Cihaz Ayarları',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 16),

            const Text('📶 WiFi',
                style: TextStyle(fontWeight: FontWeight.w600,
                    color: Colors.blueGrey)),
            const SizedBox(height: 8),
            TextField(
              controller: _ssidCtrl,
              decoration: const InputDecoration(
                labelText: 'WiFi Adı (SSID)',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.wifi),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _passCtrl,
              obscureText: !_sifrGoster,
              decoration: InputDecoration(
                labelText: 'WiFi Şifresi',
                border: const OutlineInputBorder(),
                prefixIcon: const Icon(Icons.lock),
                suffixIcon: IconButton(
                  icon: Icon(_sifrGoster
                      ? Icons.visibility_off : Icons.visibility),
                  onPressed: () =>
                      setState(() => _sifrGoster = !_sifrGoster),
                ),
              ),
            ),
            const SizedBox(height: 16),

            const Text('📱 Telegram Chat ID',
                style: TextStyle(fontWeight: FontWeight.w600,
                    color: Colors.blueGrey)),
            const SizedBox(height: 8),
            TextField(
              controller: _telegramCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Chat ID',
                hintText: 'Örnek: 123456789',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.send),
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Chat ID almak için @Bidevre_deprem_alarm_bot\'a /start yazın.',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
            const SizedBox(height: 16),

            ElevatedButton.icon(
              onPressed: _ayarlariGonder,
              icon: Icon(_bagliMi ? Icons.send : Icons.save),
              label: Text(_bagliMi ? 'Cihaza Gönder' : 'Kaydet (Cihaz bağlı değil)'),
              style: ElevatedButton.styleFrom(
                backgroundColor: _bagliMi ? Colors.deepOrange : Colors.blueGrey,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _telegramBilgiKarti() {
    return Card(
      color: Colors.blue.withOpacity(0.05),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: const [
            Row(children: [
              Icon(Icons.info_outline, color: Colors.blue),
              SizedBox(width: 8),
              Text('Telegram Bildirimi Nasıl Kurulur?',
                  style: TextStyle(fontWeight: FontWeight.bold,
                      color: Colors.blue)),
            ]),
            SizedBox(height: 8),
            Text(
              '1. Telegram\'da @Bidevre_deprem_alarm_bot\'u aratın\n'
              '2. "Başlat" veya /start yazın\n'
              '3. Bot size Chat ID\'nizi söyleyecek\n'
              '4. O numarayı yukarıdaki alana girin\n'
              '5. Deprem olunca anında Telegram bildirimi alırsınız.',
              style: TextStyle(fontSize: 13, height: 1.7),
            ),
          ],
        ),
      ),
    );
  }

  Widget _alarmKarti() {
    final bool deprem = _sonAlarm.contains('DEPREM');
    final bool hafif  = _sonAlarm.contains('HAFIF');
    Color   renk = deprem ? Colors.red : (hafif ? Colors.orange : Colors.grey);
    IconData ikon = deprem ? Icons.warning_rounded
        : (hafif ? Icons.warning_amber_rounded : Icons.history);

    return Card(
      color: renk.withOpacity(0.07),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(ikon, color: renk),
              const SizedBox(width: 8),
              Text('Son Alarm', style: TextStyle(fontSize: 16,
                  fontWeight: FontWeight.bold, color: renk)),
            ]),
            const SizedBox(height: 8),
            Text(_sonAlarm, style: const TextStyle(fontSize: 14)),
          ],
        ),
      ),
    );
  }
}
