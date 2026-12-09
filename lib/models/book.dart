import '../reader/rich_doc.dart';

class Chapter {
  final int index;
  final String title;
  final int charStart;
  final String text;

  /// Markdown 书籍的块化正文：有值时分页与绘制都按块走，
  /// 图片、标题字号、代码块才能显示出来。
  final RichDoc? rich;

  const Chapter({
    required this.index,
    required this.title,
    required this.charStart,
    required this.text,
    this.rich,
  });

  int get charCount => text.length;
}

class Book {
  final String id;
  String title;
  String author;
  String filePath;
  int charCount;
  int chapterCount;
  int lastChapter;
  int lastCharOffset;
  double progress;
  DateTime addedAt;
  DateTime lastOpenedAt;
  int fileSize;
  int parserVersion;
  bool inShelf;
  String format;
  bool favorite;
  bool trashed;
  String shelfId;
  String coverPath;

  /// 扫描版 PDF（无文字层），阅读时逐页渲染原页。
  bool scannedPdf;
  int pdfPages;

  /// 坚果云中的书籍路径。
  String driveItemId;

  /// 云端文件版本标记，用于判断文件是否被改动。
  String driveETag;

  /// 云端封面文件 ID（covers 目录里的 sidecar）。
  String coverDriveItemId;

  /// 云端 books 目录里的文件名，按需下载时用它落盘。
  String remoteName;

  /// 云端文件已被删除：书架保留记录并标记「文件缺失」。
  bool cloudMissing;

  /// 最近一次本地修改时间，多设备合并索引时按新者胜。
  DateTime updatedAt;

  /// 最近一次「读到哪里」被写入的时间；阅读进度按它单独比较，
  /// 避免一台设备只改了收藏就把另一台的新进度盖掉。
  DateTime progressUpdatedAt;

  Book({
    required this.id,
    required this.title,
    required this.author,
    required this.filePath,
    required this.charCount,
    required this.chapterCount,
    required this.addedAt,
    required this.lastOpenedAt,
    this.lastChapter = 0,
    this.lastCharOffset = 0,
    this.progress = 0,
    this.fileSize = -1,
    this.parserVersion = 0,
    this.inShelf = false,
    this.format = 'txt',
    this.favorite = false,
    this.trashed = false,
    this.shelfId = '',
    this.coverPath = '',
    this.scannedPdf = false,
    this.pdfPages = 0,
    this.driveItemId = '',
    this.driveETag = '',
    this.coverDriveItemId = '',
    this.remoteName = '',
    this.cloudMissing = false,
    DateTime? updatedAt,
    DateTime? progressUpdatedAt,
  }) : updatedAt = updatedAt ?? lastOpenedAt,
       progressUpdatedAt = progressUpdatedAt ?? updatedAt ?? lastOpenedAt;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'author': author,
    'filePath': filePath,
    'charCount': charCount,
    'chapterCount': chapterCount,
    'lastChapter': lastChapter,
    'lastCharOffset': lastCharOffset,
    'progress': progress,
    'addedAt': addedAt.toIso8601String(),
    'lastOpenedAt': lastOpenedAt.toIso8601String(),
    'fileSize': fileSize,
    'parserVersion': parserVersion,
    'inShelf': inShelf,
    'format': format,
    'favorite': favorite,
    'trashed': trashed,
    'shelfId': shelfId,
    'coverPath': coverPath,
    'scannedPdf': scannedPdf,
    'pdfPages': pdfPages,
    'driveItemId': driveItemId,
    'driveETag': driveETag,
    'coverDriveItemId': coverDriveItemId,
    'remoteName': remoteName,
    'cloudMissing': cloudMissing,
    'updatedAt': updatedAt.toIso8601String(),
    'progressUpdatedAt': progressUpdatedAt.toIso8601String(),
  };

  factory Book.fromJson(Map<String, dynamic> json) => Book(
    id: json['id'] as String,
    title: json['title'] as String? ?? '未命名',
    author: json['author'] as String? ?? '佚名',
    filePath: json['filePath'] as String? ?? '',
    charCount: (json['charCount'] as num?)?.toInt() ?? 0,
    chapterCount: (json['chapterCount'] as num?)?.toInt() ?? 0,
    lastChapter: (json['lastChapter'] as num?)?.toInt() ?? 0,
    lastCharOffset: (json['lastCharOffset'] as num?)?.toInt() ?? 0,
    progress: (json['progress'] as num?)?.toDouble() ?? 0,
    addedAt:
        DateTime.tryParse(json['addedAt'] as String? ?? '') ?? DateTime.now(),
    lastOpenedAt:
        DateTime.tryParse(json['lastOpenedAt'] as String? ?? '') ??
        DateTime.now(),
    fileSize: (json['fileSize'] as num?)?.toInt() ?? -1,
    parserVersion: (json['parserVersion'] as num?)?.toInt() ?? 0,
    inShelf: json['inShelf'] as bool? ?? true,
    format: json['format'] as String? ?? 'txt',
    favorite: json['favorite'] as bool? ?? false,
    trashed: json['trashed'] as bool? ?? false,
    shelfId: json['shelfId'] as String? ?? '',
    coverPath: json['coverPath'] as String? ?? '',
    scannedPdf: json['scannedPdf'] as bool? ?? false,
    pdfPages: (json['pdfPages'] as num?)?.toInt() ?? 0,
    driveItemId: json['driveItemId'] as String? ?? '',
    driveETag: json['driveETag'] as String? ?? '',
    coverDriveItemId: json['coverDriveItemId'] as String? ?? '',
    remoteName: json['remoteName'] as String? ?? '',
    cloudMissing: json['cloudMissing'] as bool? ?? false,
    updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? ''),
    progressUpdatedAt: DateTime.tryParse(
      json['progressUpdatedAt'] as String? ?? '',
    ),
  );
}
