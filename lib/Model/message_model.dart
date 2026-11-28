class MessageModel {
  const MessageModel({
    required this.id,
    required this.senderId,
    this.senderName,
    this.senderEmail,
    required this.receiverId,
    required this.message,
    required this.createdAt,
  });

  final String id;
  final String senderId;
  final String? senderName;
  final String? senderEmail;
  final String receiverId;
  final String message;
  final DateTime createdAt;

  factory MessageModel.fromJson(Map<String, dynamic> json) {
    return MessageModel(
      id: (json['_id'] ?? json['id'] ?? '').toString(),
      senderId: _idOf(json['sender']),
      senderName: json['senderName']?.toString() ??
          (json['sender'] is Map ? json['sender']['name']?.toString() : null),
      senderEmail: json['senderEmail']?.toString() ??
          (json['sender'] is Map ? json['sender']['email']?.toString() : null),
      receiverId: _idOf(json['receiver']),
      message: json['message']?.toString() ?? '',
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '')?.toLocal() ??
          DateTime.now(),
    );
  }

  static String _idOf(dynamic value) {
    if (value is Map) {
      return (value['_id'] ?? value['id'] ?? '').toString();
    }
    return value?.toString() ?? '';
  }
}
