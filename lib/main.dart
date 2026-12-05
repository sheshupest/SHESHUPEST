import 'dart:ui' as ui;
import 'dart:convert';
import 'dart:typed_data';
import 'dart:html' as html;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:camera/camera.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:intl/intl.dart';

const String backendUrl = 'http://127.0.0.1:5000';

const Color forest = Color(0xFF153D2B);
const Color green = Color(0xFF2E8B57);
const Color mint = Color(0xFFE7F3EB);
const Color cream = Color(0xFFF6F8F4);
const Color ink = Color(0xFF18231D);
const Color muted = Color(0xFF77837B);
const Color red = Color(0xFFD95D52);
const Color amber = Color(0xFFF0A83A);

void main() {
  runApp(const PestGuardApp());
}

class PestGuardApp extends StatelessWidget {
  const PestGuardApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'PestGuard',
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: cream,
        colorScheme: ColorScheme.fromSeed(
          seedColor: green,
          primary: forest,
        ),
      ),
      home: const MainShell(),
    );
  }
}

class ScanRecord {
  final String pest;
  final double confidence;
  final bool detected;
  final String hardware;
  final DateTime date;

  ScanRecord({
    required this.pest,
    required this.confidence,
    required this.detected,
    required this.hardware,
    required this.date,
  });

  Map<String, dynamic> toJson() => {
        'pest': pest,
        'confidence': confidence,
        'detected': detected,
        'hardware': hardware,
        'date': date.toIso8601String(),
      };

  factory ScanRecord.fromJson(Map<String, dynamic> json) {
    return ScanRecord(
      pest: json['pest'] ?? 'Unknown',
      confidence: (json['confidence'] ?? 0).toDouble(),
      detected: json['detected'] == true,
      hardware: json['hardware'] ?? 'Unknown',
      date: DateTime.tryParse(json['date'] ?? '') ?? DateTime.now(),
    );
  }
}

Map<String, String> getPestInfo(String pest) {
  final name = pest.toLowerCase();

  if (name.contains('grasshopper')) {
    return {
      'type': 'Chewing insect',
      'danger': 'Medium',
      'crop': 'Vegetables, cereals and leafy crops',
      'damage': 'Feeds on leaves and may cause defoliation.',
      'action':
          'Inspect leaves and monitor pest numbers. Follow locally recommended pest management guidance.',
    };
  }

  if (name.contains('tomato hornworm')) {
    return {
      'type': 'Caterpillar / moth larva',
      'danger': 'High',
      'crop': 'Tomato and related crops',
      'damage': 'Can consume leaves and damage developing fruits.',
      'action':
          'Inspect plants and seek locally recommended control guidance.',
    };
  }

  if (name.contains('aphid')) {
    return {
      'type': 'Sap-sucking insect',
      'danger': 'Medium',
      'crop': 'Vegetables and many other crops',
      'damage': 'Feeds on plant sap and may transmit plant viruses.',
      'action': 'Inspect new growth and monitor colonies.',
    };
  }

  return {
    'type': 'Identification required',
    'danger': 'Unrated',
    'crop': 'Depends on pest species',
    'damage': 'No specific damage information available.',
    'action':
        'Confirm the pest species before choosing a control method.',
  };
}

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  final ImagePicker picker = ImagePicker();
  final TextEditingController ipController = TextEditingController();

  CameraController? cameraController;
  bool cameraInitializing = false;
  Uint8List? selectedImageBytes;

  int pageIndex = 0;
  bool scanning = false;
  bool loading = true;
  bool backendOnline = false;
  bool hardwareOnline = false;

  String hardwareIp = '192.168.137.145';
  String statusMessage = 'Select an image to begin.';
  String? errorMessage;

  Map<String, dynamic>? detection;
  List<ScanRecord> history = [];

  @override
  void initState() {
    super.initState();
    ipController.text = hardwareIp;
    loadData();
  }

  @override
  void dispose() {
    cameraController?.dispose();
    ipController.dispose();
    super.dispose();
  }

  Future<void> startLiveCamera() async {
    if (cameraInitializing) return;

    setState(() {
      cameraInitializing = true;
      errorMessage = null;
      statusMessage = 'Opening live camera...';
      selectedImageBytes = null;
      detection = null;
      pageIndex = 1;
    });

    CameraController? openingController;
    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        throw Exception('No camera was found on this device.');
      }

      openingController = CameraController(
        cameras.first,
        ResolutionPreset.high,
        enableAudio: false,
      );

      await openingController.initialize();

      if (!mounted) {
        await openingController.dispose();
        return;
      }

      final previousController = cameraController;
      cameraController = openingController;
      await previousController?.dispose();

      setState(() {
        statusMessage = 'Live camera ready. Point it at a crop or pest.';
        cameraInitializing = false;
      });
    } catch (e) {
      await openingController?.dispose();
      if (!mounted) return;
      setState(() {
        cameraInitializing = false;
        errorMessage =
            'Could not open the camera: $e. Check Chrome camera permission and try again.';
        statusMessage = 'Camera is unavailable.';
      });
    }
  }

  Future<void> captureLiveImage() async {
    final controller = cameraController;
    if (controller == null || !controller.value.isInitialized) return;

    try {
      setState(() {
        statusMessage = 'Capturing image...';
        errorMessage = null;
      });

      final picture = await controller.takePicture();
      final bytes = await picture.readAsBytes();
      await controller.dispose();

      if (!mounted) return;

      cameraController = null;
      setState(() {
        selectedImageBytes = bytes;
        detection = null;
        statusMessage = 'Image captured. Analyse it or retake the photo.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        errorMessage = 'Could not capture image: $e';
        statusMessage = 'Capture failed.';
      });
    }
  }

  Future<void> retakeLiveImage() async {
    setState(() {
      selectedImageBytes = null;
      detection = null;
      errorMessage = null;
    });
    await startLiveCamera();
  }

  Future<void> loadData() async {
    final prefs = await SharedPreferences.getInstance();

    final savedHistory = prefs.getString('pestguard_history');
    final savedIp = prefs.getString('pestguard_hardware_ip');

    if (savedHistory != null) {
      try {
        final decoded = jsonDecode(savedHistory) as List;
        history = decoded
            .map((item) => ScanRecord.fromJson(
                  Map<String, dynamic>.from(item),
                ))
            .toList();
      } catch (_) {
        history = [];
      }
    }

    if (savedIp != null && savedIp.isNotEmpty) {
      hardwareIp = savedIp;
      ipController.text = savedIp;
    }

    if (mounted) {
      setState(() => loading = false);
    }

    await checkConnections();
  }

  Future<void> saveHistory() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'pestguard_history',
      jsonEncode(history.map((item) => item.toJson()).toList()),
    );
  }

  Future<void> chooseImage(ImageSource source) async {
    try {
      final activeCamera = cameraController;
      if (activeCamera != null) {
        setState(() => cameraController = null);
        await activeCamera.dispose();
      }

      final image = await picker.pickImage(
        source: source,
        imageQuality: 88,
        maxWidth: 1800,
      );

      if (image == null) return;

      final bytes = await image.readAsBytes();

      if (!mounted) return;

      setState(() {
        selectedImageBytes = bytes;
        detection = null;
        errorMessage = null;
        statusMessage = 'Image ready for AI analysis.';
        pageIndex = 1;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        errorMessage = 'Could not select image: $e';
      });
    }
  }

  Future<void> runDetection() async {
    if (selectedImageBytes == null) {
      setState(() {
        errorMessage = 'Choose an image first.';
      });
      return;
    }

    setState(() {
      scanning = true;
      errorMessage = null;
      statusMessage = 'AI is analysing your image...';
      detection = null;
    });

    try {
      final request = http.MultipartRequest(
        'POST',
        Uri.parse('$backendUrl/detect'),
      );

      request.files.add(
        http.MultipartFile.fromBytes(
          'image',
          selectedImageBytes!,
          filename: 'pest_image.jpg',
        ),
      );

      final streamed = await request.send().timeout(
        const Duration(seconds: 130),
      );

      final response = await http.Response.fromStream(streamed);
      final body = jsonDecode(response.body);

      if (body is! Map) {
        throw Exception('Unexpected backend response.');
      }

      if (response.statusCode != 200 || body['success'] != true) {
        throw Exception(body['error'] ?? 'Detection failed.');
      }

      final pest =
          (body['pest'] ?? body['pest_name'] ?? 'None').toString();

      final rawConfidence = (body['confidence'] ?? 0).toDouble();
      final confidence = rawConfidence > 0 && rawConfidence <= 1
          ? rawConfidence * 100
          : rawConfidence;

      final detected = body['detected'] == true;

      final hardware = body['hardware'] is Map
          ? Map<String, dynamic>.from(body['hardware'])
          : <String, dynamic>{};

      final hardwareSent = hardware['sent'] == true ||
          body['hardware_status'] == 'updated';

      final record = ScanRecord(
        pest: pest,
        confidence: confidence,
        detected: detected,
        hardware: hardwareSent ? 'Connected' : 'Not responding',
        date: DateTime.now(),
      );

      history.insert(0, record);
      await saveHistory();

      if (!mounted) return;

      setState(() {
        detection = Map<String, dynamic>.from(body);
        statusMessage = detected
            ? 'Pest detected successfully.'
            : 'No pest detected in this image.';
        hardwareOnline = hardwareSent;
      });

      await downloadScanReport(record);
    } catch (e) {
      if (!mounted) return;

      setState(() {
        errorMessage = e.toString().replaceFirst('Exception: ', '');
        statusMessage = 'Scan could not be completed.';
      });
    } finally {
      if (mounted) {
        setState(() => scanning = false);
      }
    }
  }  // AUTOMATIC ONE-PAGE, COLOURFUL PDF FOR THIS SCAN ONLY

  Future<void> downloadScanReport(ScanRecord record) async {
    try {
      final pdf = pw.Document();

      final info = record.detected
          ? getPestInfo(record.pest)
          : {
              'type': 'No pest detected',
              'danger': 'Not applicable',
              'crop': 'No affected crop identified',
              'damage': 'No pest damage identified in this scan.',
              'action': 'Continue regular crop monitoring.',
            };

      final date = DateFormat('dd MMM yyyy, hh:mm a').format(record.date);
      final confidence = record.confidence.clamp(0, 100).toDouble();
      final confidenceFlex = confidence.round().clamp(1, 100).toInt();
      final remainingFlex = (100 - confidence.round()).clamp(1, 100).toInt();

      final blue = PdfColor.fromInt(0xFF2475D8);
      final darkBlue = PdfColor.fromInt(0xFF174A82);
      final paleBlue = PdfColor.fromInt(0xFFE7F2FF);
      final lightBlue = PdfColor.fromInt(0xFFD5E9FF);
      final ink = PdfColor.fromInt(0xFF243447);
      final grey = PdfColor.fromInt(0xFF667085);
      final paleGrey = PdfColor.fromInt(0xFFF3F5F7);
      final greenPdf = PdfColor.fromInt(0xFF239653);
      final paleGreen = PdfColor.fromInt(0xFFE8F5EC);
      final redPdf = PdfColor.fromInt(0xFFD83B45);
      final paleRed = PdfColor.fromInt(0xFFFFE9EA);
      final amberPdf = PdfColor.fromInt(0xFFB7791F);
      final paleAmber = PdfColor.fromInt(0xFFFFF4D9);

      final danger = info['danger'] ?? 'Unrated';
      final dangerColor = danger.toLowerCase() == 'high'
          ? redPdf
          : danger.toLowerCase() == 'medium'
              ? amberPdf
              : greenPdf;
      final dangerBackground = danger.toLowerCase() == 'high'
          ? paleRed
          : danger.toLowerCase() == 'medium'
              ? paleAmber
              : paleGreen;

      pw.Widget sectionTitle(String title) {
        return pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 8),
          child: pw.Text(
            title.toUpperCase(),
            style: pw.TextStyle(
              fontSize: 10,
              fontWeight: pw.FontWeight.bold,
              color: blue,
              letterSpacing: 1.1,
            ),
          ),
        );
      }

      pw.Widget statCard(
        String label,
        String value,
        PdfColor valueColor,
        PdfColor background,
      ) {
        return pw.Expanded(
          child: pw.Container(
            padding: const pw.EdgeInsets.all(11),
            decoration: pw.BoxDecoration(
              color: background,
              borderRadius: pw.BorderRadius.circular(9),
              border: pw.Border.all(color: lightBlue, width: 0.6),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  label.toUpperCase(),
                  style: pw.TextStyle(
                    fontSize: 7,
                    color: grey,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
                pw.SizedBox(height: 5),
                pw.Text(
                  value,
                  maxLines: 2,
                  style: pw.TextStyle(
                    fontSize: 15,
                    color: valueColor,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
        );
      }

      pw.Widget infoRow(String label, String value) {
        return pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 7),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.SizedBox(
                width: 105,
                child: pw.Text(
                  label,
                  style: pw.TextStyle(fontSize: 9, color: grey),
                ),
              ),
              pw.Expanded(
                child: pw.Text(
                  value,
                  style: pw.TextStyle(
                    fontSize: 9,
                    color: ink,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        );
      }

      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.fromLTRB(30, 28, 30, 26),
          build: (context) {
            return pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                // Branded report header
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: pw.CrossAxisAlignment.center,
                  children: [
                    pw.Text(
                      'PESTGUARD',
                      style: pw.TextStyle(
                        fontSize: 18,
                        fontWeight: pw.FontWeight.bold,
                        color: blue,
                        letterSpacing: 1.5,
                      ),
                    ),
                    pw.Text(
                      'AI CROP PROTECTION',
                      style: pw.TextStyle(
                        fontSize: 8,
                        fontWeight: pw.FontWeight.bold,
                        color: grey,
                        letterSpacing: 1,
                      ),
                    ),
                  ],
                ),
                pw.SizedBox(height: 9),
                pw.Container(height: 2, color: blue),
                pw.SizedBox(height: 17),

                pw.Text(
                  'Pest Detection Report',
                  style: pw.TextStyle(
                    fontSize: 22,
                    fontWeight: pw.FontWeight.bold,
                    color: ink,
                  ),
                ),
                pw.SizedBox(height: 4),
                pw.Text(
                  'A summary of one AI crop-image scan and its recommended next steps.',
                  style: pw.TextStyle(fontSize: 9, color: grey),
                ),
                pw.SizedBox(height: 16),

                sectionTitle('Detection details'),
                pw.Container(
                  width: double.infinity,
                  padding: const pw.EdgeInsets.all(13),
                  decoration: pw.BoxDecoration(
                    color: paleBlue,
                    borderRadius: pw.BorderRadius.circular(10),
                    border: pw.Border.all(color: lightBlue),
                  ),
                  child: pw.Column(
                    children: [
                      infoRow(
                        'Pest detected',
                        record.detected ? record.pest : 'No pest detected',
                      ),
                      infoRow('Scan date and time', date),
                      infoRow(
                        'Detection status',
                        record.detected ? 'Pest found' : 'No pest found',
                      ),
                      infoRow('Hardware status', record.hardware),
                    ],
                  ),
                ),
                pw.SizedBox(height: 15),

                sectionTitle('Analysis overview'),
                pw.Row(
                  children: [
                    statCard(
                      'Confidence',
                      '${confidence.toStringAsFixed(1)}%',
                      blue,
                      paleBlue,
                    ),
                    pw.SizedBox(width: 9),
                    statCard(
                      'Danger level',
                      danger,
                      dangerColor,
                      dangerBackground,
                    ),
                    pw.SizedBox(width: 9),
                    statCard(
                      'Pest type',
                      info['type']!,
                      darkBlue,
                      paleGrey,
                    ),
                  ],
                ),
                pw.SizedBox(height: 14),

                sectionTitle('Confidence analysis'),
                pw.Container(
                  width: double.infinity,
                  padding: const pw.EdgeInsets.all(12),
                  decoration: pw.BoxDecoration(
                    color: paleGrey,
                    borderRadius: pw.BorderRadius.circular(9),
                    border: pw.Border.all(color: PdfColors.grey300, width: 0.5),
                  ),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Text(
                            'AI confidence for this scan',
                            style: pw.TextStyle(fontSize: 9, color: ink),
                          ),
                          pw.Text(
                            '${confidence.toStringAsFixed(1)}%',
                            style: pw.TextStyle(
                              fontSize: 10,
                              color: blue,
                              fontWeight: pw.FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                      pw.SizedBox(height: 8),
                      pw.ClipRRect(
                        horizontalRadius: 5,
                        verticalRadius: 5,
                        child: pw.Row(
                          children: [
                            pw.Expanded(
                              flex: confidenceFlex,
                              child: pw.Container(height: 11, color: blue),
                            ),
                            pw.Expanded(
                              flex: remainingFlex,
                              child: pw.Container(
                                height: 11,
                                color: PdfColors.grey300,
                              ),
                            ),
                          ],
                        ),
                      ),
                      pw.SizedBox(height: 5),
                      pw.Text(
                        'This bar represents the confidence of this individual detection, not previous scans.',
                        style: pw.TextStyle(fontSize: 7, color: grey),
                      ),
                    ],
                  ),
                ),
                pw.SizedBox(height: 15),

                sectionTitle('Crop damage information'),
                pw.Container(
                  width: double.infinity,
                  padding: const pw.EdgeInsets.all(12),
                  decoration: pw.BoxDecoration(
                    color: PdfColors.white,
                    borderRadius: pw.BorderRadius.circular(9),
                    border: pw.Border.all(color: PdfColors.grey300, width: 0.6),
                  ),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.start,
                    children: [
                      infoRow('Affected crops', info['crop']!),
                      infoRow('Possible damage', info['damage']!),
                    ],
                  ),
                ),
                pw.SizedBox(height: 14),

                sectionTitle('Prevention method'),
                pw.Container(
                  width: double.infinity,
                  padding: const pw.EdgeInsets.all(13),
                  decoration: pw.BoxDecoration(
                    color: paleGreen,
                    borderRadius: pw.BorderRadius.circular(9),
                    border: pw.Border.all(
                      color: PdfColor.fromInt(0xFFCBE8D3),
                    ),
                  ),
                  child: pw.Text(
                    info['action']!,
                    style: pw.TextStyle(
                      fontSize: 9,
                      color: ink,
                      lineSpacing: 3,
                    ),
                  ),
                ),

                pw.Spacer(),
                pw.Container(height: 1, color: lightBlue),
                pw.SizedBox(height: 8),
                pw.Row(
                  mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                  children: [
                    pw.Text(
                      'PESTGUARD  •  AI-POWERED CROP PROTECTION',
                      style: pw.TextStyle(
                        fontSize: 7,
                        color: grey,
                        fontWeight: pw.FontWeight.bold,
                      ),
                    ),
                    pw.Text(
                      'Individual scan report',
                      style: pw.TextStyle(fontSize: 7, color: grey),
                    ),
                  ],
                ),
                pw.SizedBox(height: 6),
                pw.Text(
                  'AI identification and confidence are estimates. Inspect the crop and confirm the pest before taking action.',
                  style: pw.TextStyle(fontSize: 7, color: grey),
                ),
              ],
            );
          },
        ),
      );

      final bytes = await pdf.save();
      final blob = html.Blob([bytes], 'application/pdf');
      final url = html.Url.createObjectUrlFromBlob(blob);

      final safeName = record.pest.replaceAll(
        RegExp(r'[^a-zA-Z0-9]+'),
        '_',
      );
      final timestamp = DateFormat('yyyyMMdd_HHmmss').format(record.date);
      final anchor = html.AnchorElement(href: url)
        ..download = 'PestGuard_${safeName}_$timestamp.pdf'
        ..style.display = 'none';

      html.document.body?.children.add(anchor);
      anchor.click();
      anchor.remove();

      Future.delayed(const Duration(seconds: 2), () {
        html.Url.revokeObjectUrl(url);
      });

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Individual PestGuard PDF report downloaded.'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('PDF download failed: $e')),
        );
      }
    }
  }

  Future<void> checkConnections() async {
    try {
      final response = await http
          .get(Uri.parse('$backendUrl/health'))
          .timeout(const Duration(seconds: 5));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        backendOnline = data['status'] == 'online' || data['status'] == 'healthy';
      } else {
        backendOnline = false;
      }
    } catch (_) {
      backendOnline = false;
    }

    try {
      final response = await http
          .get(Uri.parse('$backendUrl/hardware/status'))
          .timeout(const Duration(seconds: 5));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        hardwareOnline = data['connected'] == true;
      } else {
        hardwareOnline = false;
      }
    } catch (_) {
      hardwareOnline = false;
    }

    if (mounted) setState(() {});
  }

  Future<void> configureHardwareIp(String ip) async {
    final cleaned = ip.trim();

    try {
      final response = await http.post(
        Uri.parse('$backendUrl/hardware/config'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'ip': cleaned}),
      ).timeout(const Duration(seconds: 5));

      final data = jsonDecode(response.body);

      if (response.statusCode != 200 || data['success'] != true) {
        throw Exception(data['error'] ?? 'Could not save IP.');
      }

      hardwareIp = cleaned;

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('pestguard_hardware_ip', cleaned);

      await checkConnections();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('NodeMCU IP saved.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('IP update failed: $e')),
        );
      }
    }
  }

  // EXISTING HISTORY PDF EXPORT

  Future<void> exportReport() async {
    final pdf = pw.Document();

    pdf.addPage(
      pw.MultiPage(
        build: (context) => [
          pw.Header(
            level: 0,
            child: pw.Text('PestGuard Detection Report'),
          ),
          pw.Text(
            'Generated: ${DateFormat('dd MMM yyyy, hh:mm a').format(DateTime.now())}',
          ),
          pw.SizedBox(height: 18),
          pw.Text('Total scans: ${history.length}'),
          pw.Text(
            'Pest detections: ${history.where((r) => r.detected).length}',
          ),
          pw.SizedBox(height: 18),
          if (history.isEmpty)
            pw.Text('No scans have been recorded.')
          else
            pw.TableHelper.fromTextArray(
              headers: ['Pest', 'Confidence', 'Result', 'Date'],
              data: history.map((r) => [
                r.pest,
                '${r.confidence.toStringAsFixed(1)}%',
                r.detected ? 'Detected' : 'Not detected',
                DateFormat('dd/MM/yy HH:mm').format(r.date),
              ]).toList(),
            ),
          pw.SizedBox(height: 20),
          pw.Text(
            'AI results are estimates. Confirm findings by inspecting the crop.',
          ),
        ],
      ),
    );

    await Printing.layoutPdf(
      onLayout: (_) async => pdf.save(),
      name: 'PestGuard_Report.pdf',
    );
  }

  Future<void> clearHistory() async {
    history.clear();
    await saveHistory();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      dashboardPage(),
      scannerPage(),
      historyPage(),
      analyticsPage(),
      settingsPage(),
    ];

    return Scaffold(
      body: SafeArea(
        child: loading
            ? const Center(child: CircularProgressIndicator())
            : pages[pageIndex],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: pageIndex,
        onDestinationSelected: (index) {
          setState(() => pageIndex = index);
        },
        backgroundColor: Colors.white,
        indicatorColor: mint,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.document_scanner_outlined),
            selectedIcon: Icon(Icons.document_scanner),
            label: 'Scan',
          ),
          NavigationDestination(
            icon: Icon(Icons.history),
            label: 'History',
          ),
          NavigationDestination(
            icon: Icon(Icons.analytics_outlined),
            label: 'Analytics',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            label: 'Settings',
          ),
        ],
      ),
    );
  }  Widget dashboardPage() {
    final detectedCount = history.where((r) => r.detected).length;

    return pageLayout(
      title: 'PestGuard',
      subtitle: 'AI-powered crop protection',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: forest,
              borderRadius: BorderRadius.circular(22),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'SMART FARMING',
                  style: TextStyle(
                    color: Color(0xFFBCE3C8),
                    letterSpacing: 2,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Detect pests.\nProtect crops.',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 28,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Analyse crop images using AI and monitor your hardware.',
                  style: TextStyle(color: Colors.white70),
                ),
                const SizedBox(height: 20),
                FilledButton.icon(
                  onPressed: startLiveCamera,
                  icon: const Icon(Icons.add_a_photo),
                  label: const Text('Start a new scan'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: metricCard(
                  'Total scans',
                  '${history.length}',
                  Icons.image_search,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: metricCard(
                  'Pests found',
                  '$detectedCount',
                  Icons.bug_report,
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const SectionTitle('System status'),
          statusTile('AI backend', backendOnline),
          statusTile('NodeMCU hardware', hardwareOnline),
          const SizedBox(height: 20),
          const SectionTitle('Recent activity'),
          const SizedBox(height: 10),
          if (history.isEmpty)
            emptyState('No scans yet', 'Your scan history will appear here.')
          else
            ...history.take(3).map(historyTile),
          OutlinedButton.icon(
            onPressed: () => setState(() => pageIndex = 2),
            icon: const Icon(Icons.history),
            label: const Text('View all history'),
          ),
        ],
      ),
    );
  }

  Widget scannerPage() {
    final result = detection;
    final detected = result?['detected'] == true;
    final pest = result?['pest']?.toString() ?? '';
    final confidence = (result?['confidence'] ?? 0).toDouble();
    final info = getPestInfo(pest);

    final cameraReady = cameraController != null &&
        cameraController!.value.isInitialized;

    return pageLayout(
      title: 'AI Scanner',
      subtitle: 'Capture a crop image or upload one for analysis',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            height: 280,
            decoration: BoxDecoration(
              color: const Color(0xFFEAF0E9),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: const Color(0xFFDCE6DC)),
            ),
            clipBehavior: Clip.antiAlias,
            child: cameraReady
                ? CameraPreview(cameraController!)
                : selectedImageBytes != null
                    ? Image.memory(
                        selectedImageBytes!,
                        fit: BoxFit.contain,
                      )
                    : cameraInitializing
                        ? const Center(
                            child: CircularProgressIndicator(),
                          )
                        : const Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.add_photo_alternate_outlined,
                                size: 52,
                                color: green,
                              ),
                              SizedBox(height: 8),
                              Text(
                                'No image selected',
                                style: TextStyle(color: muted),
                              ),
                            ],
                          ),
          ),
          const SizedBox(height: 14),

          if (cameraReady) ...[
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: scanning ? null : captureLiveImage,
                icon: const Icon(Icons.camera),
                label: const Text('CAPTURE IMAGE'),
              ),
            ),
          ] else if (selectedImageBytes != null) ...[
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: scanning ? null : retakeLiveImage,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retake'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: scanning ? null : runDetection,
                    icon: const Icon(Icons.search),
                    label: const Text('ANALYSE IMAGE'),
                  ),
                ),
              ],
            ),
          ] else ...[
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: scanning || cameraInitializing
                    ? null
                    : startLiveCamera,
                icon: const Icon(Icons.videocam),
                label: Text(
                  cameraInitializing ? 'Opening camera...' : 'OPEN LIVE CAMERA',
                ),
              ),
            ),
          ],

          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: scanning ? null : () => chooseImage(ImageSource.gallery),
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('Gallery'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: scanning ? null : () => chooseImage(ImageSource.camera),
                  icon: const Icon(Icons.camera_alt_outlined),
                  label: const Text('Camera capture'),
                ),
              ),
            ],
          ),

          if (selectedImageBytes != null && !cameraReady) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: scanning ? null : runDetection,
                icon: scanning
                    ? const SizedBox(
                        height: 18,
                        width: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.search),
                label: Text(
                  scanning ? 'Analysing...' : 'ANALYSE IMAGE',
                ),
              ),
            ),
          ],

          const SizedBox(height: 12),
          Text(
            statusMessage,
            style: const TextStyle(color: muted),
          ),
          if (errorMessage != null)
            Card(
              color: const Color(0xFFFFE8E5),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  errorMessage!,
                  style: const TextStyle(color: Colors.red),
                ),
              ),
            ),
          if (result != null) ...[
            const SizedBox(height: 18),
            const SectionTitle('Detection report'),
            const SizedBox(height: 10),
            metricCard(
              'Pest name',
              detected ? pest : 'No pest detected',
              Icons.bug_report,
            ),
            metricCard(
              'Confidence',
              '${confidence.toStringAsFixed(1)}%',
              Icons.analytics,
            ),
            if (detected) ...[
              const SizedBox(height: 12),
              const SectionTitle('Pest information'),
              detailRow('Pest type', info['type']!),
              detailRow('Danger level', info['danger']!),
              detailRow('Affected crops', info['crop']!),
              detailRow('Possible damage', info['damage']!),
              detailRow('Suggested action', info['action']!),
            ],
            const SizedBox(height: 10),
            statusTile('NodeMCU response', hardwareOnline),
          ],
        ],
      ),
    );
  }

  Widget historyPage() {
    return pageLayout(
      title: 'Scan History',
      subtitle: '${history.length} saved records',
      trailing: IconButton(
        tooltip: 'Export PDF',
        onPressed: exportReport,
        icon: const Icon(Icons.picture_as_pdf_outlined),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (history.isEmpty)
            emptyState(
              'No scan history',
              'Run your first AI scan to create a record.',
            )
          else ...[
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: exportReport,
                    icon: const Icon(Icons.picture_as_pdf),
                    label: const Text('Export PDF'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: clearHistory,
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Clear history'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ...history.map(historyTile),
          ],
        ],
      ),
    );
  }

  // CONFIDENCE GRAPH

  Widget confidenceGraph() {
    final records = history.take(10).toList().reversed.toList();

    if (records.isEmpty) {
      return emptyState(
        'No confidence data',
        'The graph will appear after your first scan.',
      );
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFE5ECE5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Confidence level (%)',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: forest,
              fontSize: 16,
            ),
          ),
          const SizedBox(height: 18),
          SizedBox(
            height: 190,
            width: double.infinity,
            child: CustomPaint(
              painter: ConfidenceGraphPainter(
                values: records
                    .map(
                      (record) => record.confidence
                          .clamp(0, 100)
                          .toDouble(),
                    )
                    .toList(),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Showing the latest ${records.length} scans, from oldest to newest.',
            style: const TextStyle(color: muted, fontSize: 11),
          ),
        ],
      ),
    );
  }  Widget analyticsPage() {
    final detected = history.where((r) => r.detected).toList();
    final noPest = history.length - detected.length;
    final counts = <String, int>{};

    for (final record in detected) {
      counts[record.pest] = (counts[record.pest] ?? 0) + 1;
    }

    final sorted = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return pageLayout(
      title: 'Analytics',
      subtitle: 'Your pest detection overview',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: metricCard(
                  'Total scans',
                  '${history.length}',
                  Icons.search,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: metricCard(
                  'Pests found',
                  '${detected.length}',
                  Icons.bug_report,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          metricCard(
            'No-pest scans',
            '$noPest',
            Icons.check_circle_outline,
          ),
          const SizedBox(height: 22),
          const SectionTitle('Confidence level graph'),
          const SizedBox(height: 12),
          confidenceGraph(),
          const SizedBox(height: 22),
          const SectionTitle('Pest frequency'),
          const SizedBox(height: 12),
          if (sorted.isEmpty)
            emptyState(
              'No pest data yet',
              'Pest statistics appear after detection.',
            )
          else
            ...sorted.map((entry) {
              final ratio = entry.value / detected.length;
              return Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(child: Text(entry.key)),
                        Text('${entry.value} scans'),
                      ],
                    ),
                    const SizedBox(height: 7),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: LinearProgressIndicator(
                        value: ratio,
                        minHeight: 10,
                        backgroundColor: mint,
                        color: green,
                      ),
                    ),
                  ],
                ),
              );
            }),
          const Text(
            'Statistics are calculated from scans saved on this device.',
            style: TextStyle(color: muted, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget settingsPage() {
    return pageLayout(
      title: 'Settings',
      subtitle: 'Configure your PestGuard system',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle('Backend connection'),
          const SizedBox(height: 10),
          statusTile('Flask backend', backendOnline),
          const Text(
            backendUrl,
            style: TextStyle(color: muted, fontSize: 12),
          ),
          const SizedBox(height: 22),
          const SectionTitle('NodeMCU configuration'),
          const SizedBox(height: 8),
          TextField(
            controller: ipController,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'NodeMCU IP address',
              hintText: '192.168.137.145',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.router),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => configureHardwareIp(ipController.text),
              icon: const Icon(Icons.save),
              label: const Text('Save hardware IP'),
            ),
          ),
          const SizedBox(height: 10),
          statusTile('NodeMCU hardware', hardwareOnline),
          Text(
            'Current IP: $hardwareIp',
            style: const TextStyle(color: muted, fontSize: 12),
          ),
          const SizedBox(height: 18),
          OutlinedButton.icon(
            onPressed: checkConnections,
            icon: const Icon(Icons.refresh),
            label: const Text('Refresh connection status'),
          ),
          const SizedBox(height: 24),
          const SectionTitle('Reports and data'),
          ListTile(
            leading: const Icon(Icons.picture_as_pdf, color: green),
            title: const Text('Export scan report'),
            onTap: exportReport,
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline, color: red),
            title: const Text('Clear scan history'),
            onTap: clearHistory,
          ),
          const Divider(),
          const Text(
            'PestGuard • AI Crop Monitoring System',
            style: TextStyle(color: muted, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget pageLayout({
    required String title,
    required String subtitle,
    required Widget child,
    Widget? trailing,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth > 750;

        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 950),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: const TextStyle(
                                fontSize: 25,
                                fontWeight: FontWeight.bold,
                                color: forest,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              subtitle,
                              style: const TextStyle(color: muted),
                            ),
                          ],
                        ),
                      ),
                      if (trailing != null) trailing,
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.symmetric(
                      horizontal: wide ? 28 : 20,
                      vertical: 10,
                    ),
                    child: child,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget metricCard(String title, String value, IconData icon) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(17),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(17),
        border: Border.all(color: const Color(0xFFE5ECE5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: green, size: 25),
          const SizedBox(height: 10),
          Text(title, style: const TextStyle(color: muted)),
          const SizedBox(height: 4),
          Text(
            value,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: forest,
            ),
          ),
        ],
      ),
    );
  }

  Widget statusTile(String title, bool online) {
    return Card(
      color: Colors.white,
      child: ListTile(
        leading: Icon(
          online ? Icons.check_circle : Icons.error_outline,
          color: online ? green : red,
        ),
        title: Text(title),
        trailing: Text(
          online ? 'Online' : 'Offline',
          style: TextStyle(
            color: online ? green : red,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }

  Widget emptyState(String title, String subtitle) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          const Icon(Icons.image_search, size: 42, color: muted),
          const SizedBox(height: 8),
          Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: const TextStyle(color: muted),
          ),
        ],
      ),
    );
  }

  Widget historyTile(ScanRecord record) {
    return Card(
      color: Colors.white,
      child: ListTile(
        leading: Icon(
          record.detected ? Icons.bug_report : Icons.check_circle_outline,
          color: record.detected ? red : green,
        ),
        title: Text(record.pest),
        subtitle: Text(
          '${DateFormat('dd/MM/yyyy hh:mm a').format(record.date)}'
          '\nHardware: ${record.hardware}',
        ),
        isThreeLine: true,
        trailing: Text(
          '${record.confidence.toStringAsFixed(1)}%',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
    );
  }

  Widget detailRow(String title, String value) {
    Color valueColor = forest;
    final danger = value.toLowerCase();

    if (title == 'Danger level') {
      if (danger == 'high') {
        valueColor = red;
      } else if (danger == 'medium') {
        valueColor = amber;
      } else if (danger == 'low') {
        valueColor = green;
      }
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 115,
            child: Text(
              title,
              style: const TextStyle(color: muted),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: valueColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// CONFIDENCE GRAPH PAINTER

class ConfidenceGraphPainter extends CustomPainter {
  final List<double> values;

  ConfidenceGraphPainter({required this.values});

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty) return;

    const left = 35.0;
    const right = 10.0;
    const top = 20.0;
    const bottom = 30.0;

    final chartWidth = size.width - left - right;
    final chartHeight = size.height - top - bottom;

    final gridPaint = Paint()
      ..color = Colors.grey.shade300
      ..strokeWidth = 1;

    final linePaint = Paint()
      ..color = green
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    final dotPaint = Paint()
      ..color = forest
      ..style = PaintingStyle.fill;

    const textStyle = TextStyle(
      color: muted,
      fontSize: 10,
    );

    for (int i = 0; i <= 4; i++) {
      final y = top + chartHeight * i / 4;

      canvas.drawLine(
        Offset(left, y),
        Offset(size.width - right, y),
        gridPaint,
      );

      final label = TextPainter(
        text: TextSpan(
          text: '${100 - i * 25}%',
          style: textStyle,
        ),
        textDirection: ui.TextDirection.ltr,
      )..layout();

      label.paint(canvas, Offset(0, y - 6));
    }

    final points = <Offset>[];

    for (int i = 0; i < values.length; i++) {
      final x = values.length == 1
          ? left + chartWidth / 2
          : left + chartWidth * i / (values.length - 1);

      final y = top + chartHeight * (1 - values[i] / 100);

      points.add(Offset(x, y));
    }

    final path = Path();

    if (points.isNotEmpty) {
      path.moveTo(points.first.dx, points.first.dy);

      for (int i = 1; i < points.length; i++) {
        path.lineTo(points[i].dx, points[i].dy);
      }

      canvas.drawPath(path, linePaint);
    }

    for (int i = 0; i < points.length; i++) {
      canvas.drawCircle(points[i], 5, dotPaint);

      final label = TextPainter(
        text: TextSpan(
          text: '${values[i].toStringAsFixed(1)}%',
          style: const TextStyle(
            color: forest,
            fontSize: 10,
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: ui.TextDirection.ltr,
      )..layout();

      label.paint(
        canvas,
        Offset(
          (points[i].dx - label.width / 2)
              .clamp(left, size.width - right - label.width),
          (points[i].dy - 19)
              .clamp(0, size.height - label.height),
        ),
      );
    }
  }

  @override
  bool shouldRepaint(
    covariant ConfidenceGraphPainter oldDelegate,
  ) {
    return oldDelegate.values != values;
  }
}

class SectionTitle extends StatelessWidget {
  final String title;

  const SectionTitle(this.title, {super.key});

  @override
  Widget build(BuildContext context) {
    return Text(
      title,
      style: const TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.bold,
        color: forest,
      ),
    );
  }
}