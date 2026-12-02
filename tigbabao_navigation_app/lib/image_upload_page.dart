import 'dart:convert';
import 'dart:typed_data';
 
import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
 
class ImageUploadPage extends StatefulWidget {
  const ImageUploadPage({super.key});
 
  @override
  State<ImageUploadPage> createState() =>
      _ImageUploadPageState();
}
 
class _ImageUploadPageState extends State<ImageUploadPage> {
  // Replace these values with your Cloudinary details.
  static const cloudName = 'jxvnzgrx';
  static const uploadPreset = 'tigbabao_image_upload';
 
  final ImagePicker picker = ImagePicker();
 
  Uint8List? selectedBytes;
  String? selectedName;
  String? uploadedUrl;
 
  bool selecting = false;
  bool uploading = false;
 
  bool get busy => selecting || uploading;
 
  void showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }
 
  Future<void> selectImage() async {
    if (busy) return;
 
    setState(() {
      selecting = true;
    });
 
    try {
      final XFile? image = await picker.pickImage(
        source: ImageSource.gallery,
      );
 
      if (image == null) return;
 
      final extension =
          image.name.split('.').last.toLowerCase();
 
      if (!['jpg', 'jpeg', 'png'].contains(extension)) {
        if (!mounted) return;
 
        showMessage('Select a JPG, JPEG, or PNG image.');
        return;
      }
 
      const maxBytes = 5 * 1024 * 1024;
 
      if (await image.length() > maxBytes) {
        if (!mounted) return;
 
        showMessage('Select an image smaller than 5 MB.');
        return;
      }
 
      final bytes = await image.readAsBytes();
 
      if (!mounted) return;
 
      setState(() {
        selectedBytes = bytes;
        selectedName = image.name;
        uploadedUrl = null;
      });
    } catch (_) {
      if (!mounted) return;
 
      showMessage('Unable to select the image.');
    } finally {
      if (mounted) {
        setState(() {
          selecting = false;
        });
      }
    }
  }
 
  Future<void> uploadImage() async {
    if (busy) return;
 
    final bytes = selectedBytes;
    final filename = selectedName;
 
    if (bytes == null || filename == null) {
      showMessage('Select an image first.');
      return;
    }
 
    if (cloudName == 'YOUR_CLOUD_NAME') {
      showMessage('Enter your Cloudinary Cloud Name first.');
      return;
    }

    final user = FirebaseAuth.instance.currentUser;
    if (user == null || user.isAnonymous) {
      showMessage('Please log in before uploading.');
      return;
    }

    setState(() {
      uploading = true;
    });
 
    final client = http.Client();
 
    try {
      final url = Uri.https(
        'api.cloudinary.com',
        '/v1_1/$cloudName/image/upload',
      );
 
      final request = http.MultipartRequest('POST', url);
 
      request.fields['upload_preset'] = uploadPreset;
 
      request.files.add(
        http.MultipartFile.fromBytes(
          'file',
          bytes,
          filename: filename,
        ),
      );
 
      final response = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 60));
 
      if (response.statusCode != 200 &&
          response.statusCode != 201) {
        throw Exception(
          'Upload rejected (${response.statusCode}). '
          'Check your Cloud Name, preset, and file restrictions.',
        );
      }
 
      final data =
          jsonDecode(response.body) as Map<String, dynamic>;
 
      final secureUrl = data['secure_url'];
 
      if (secureUrl is! String || secureUrl.isEmpty) {
        throw Exception('No image URL was returned.');
      }

      if (FirebaseAuth.instance.currentUser?.uid != user.uid) {
        throw Exception('The account changed during upload.');
      }

      try {
        await FirebaseFirestore.instance
            .collection('users')
            .doc(user.uid)
            .collection('uploads')
            .add({
          'imageUrl': secureUrl,
          'publicId': data['public_id'] as String,
          'createdAt': FieldValue.serverTimestamp(),
        });
      } catch (_) {
        throw Exception(
          'The image reached Cloudinary, but its record '
          'could not be saved in Firestore. '
          'Check the database before uploading again.',
        );
      }

      if (!mounted) return;

      setState(() {
        uploadedUrl = secureUrl;
      });

      showMessage('Image uploaded and linked to your account!');
    } catch (error) {
      if (!mounted) return;
 
      showMessage(
        'Upload did not complete: $error',
      );
    } finally {
      client.close();
 
      if (mounted) {
        setState(() {
          uploading = false;
        });
      }
    }
  }
 
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cloudinary Image Upload'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Icon(
            Icons.cloud_upload,
            size: 80,
            color: Colors.indigo,
          ),
          const SizedBox(height: 16),
 
          const Text(
            'Upload Your Image',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
 
          const Text(
            'Select a JPG or PNG image smaller than 5 MB.',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
 
          OutlinedButton.icon(
            onPressed: busy ? null : selectImage,
            icon: const Icon(Icons.photo_library),
            label: Text(
              selecting ? 'Selecting...' : 'Select Image',
            ),
          ),
          const SizedBox(height: 16),
 
          if (selectedBytes != null) ...[
            Text(
              selectedName!,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
 
            Image.memory(
              selectedBytes!,
              height: 220,
              fit: BoxFit.contain,
              errorBuilder: (context, error, stackTrace) {
                return const SizedBox(
                  height: 120,
                  child: Center(
                    child: Text('Unable to preview this image.'),
                  ),
                );
              },
            ),
          ] else
            Container(
              height: 180,
              alignment: Alignment.center,
              color: Colors.grey.shade200,
              child: const Text('No image selected'),
            ),
 
          const SizedBox(height: 20),
 
          ElevatedButton.icon(
            onPressed: busy || selectedBytes == null
                ? null
                : uploadImage,
            icon: const Icon(Icons.cloud_upload),
            label: Text(
              uploading ? 'Uploading...' : 'Upload Image',
            ),
          ),
 
          if (uploading) ...[
            const SizedBox(height: 16),
            const LinearProgressIndicator(),
          ],
 
          if (uploadedUrl != null) ...[
            const SizedBox(height: 28),
 
            const Text(
              'Uploaded Image',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 12),
 
            Image.network(
              uploadedUrl!,
              height: 220,
              fit: BoxFit.contain,
              errorBuilder: (context, error, stackTrace) {
                return const Text(
                  'Image uploaded, but the preview '
                  'could not be loaded.',
                );
              },
            ),
            const SizedBox(height: 16),
 
            const Text(
              'Cloudinary Image URL',
              style: TextStyle(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
 
            SelectableText(uploadedUrl!),
          ],
        ],
      ),
    );
  }
}