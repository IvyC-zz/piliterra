import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

// This importer uses dart:io. SAF document URIs are not filesystem paths,
// so only offer directories that this process can actually enumerate.
Future<String?> showLocalDirectoryPicker(
  BuildContext context, {
  required Directory initial,
}) {
  var current = initial;
  Future<List<Directory>?> list() async {
    try {
      final dirs = await current
          .list(followLinks: false)
          .where((e) => e is Directory)
          .cast<Directory>()
          .toList();
      return dirs..sort((a, b) => a.path.compareTo(b.path));
    } on FileSystemException {
      return null;
    }
  }

  var entries = list();
  return showDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        void open(Directory dir) => setState(() {
          current = dir;
          entries = list();
        });
        return FutureBuilder<List<Directory>?>(
          future: entries,
          builder: (context, snapshot) {
            final ready =
                snapshot.connectionState == ConnectionState.done &&
                snapshot.hasData;
            return AlertDialog(
              title: const Text('选择中转目录'),
              content: SizedBox(
                width: 360,
                height: 280,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      current.path,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    TextButton(
                      onPressed: current.parent.path == current.path
                          ? null
                          : () => open(current.parent),
                      child: const Text('上一级目录'),
                    ),
                    Expanded(
                      child: ready
                          ? ListView.builder(
                              itemCount: snapshot.data!.length,
                              itemBuilder: (context, index) {
                                final dir = snapshot.data![index];
                                return ListTile(
                                  leading: const Icon(Icons.folder_outlined),
                                  title: Text(p.basename(dir.path)),
                                  onTap: () => open(dir),
                                );
                              },
                            )
                          : Center(
                              child:
                                  snapshot.connectionState ==
                                      ConnectionState.done
                                  ? const Text('无法读取此目录，请返回上一级。')
                                  : const CircularProgressIndicator(),
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: ready
                      ? () => Navigator.pop(context, current.path)
                      : null,
                  child: const Text('使用此目录'),
                ),
              ],
            );
          },
        );
      },
    ),
  );
}
