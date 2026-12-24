// SPDX-License-Identifier: LGPL-3.0-or-later
package com.iqonli.mcxviewer;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.ComponentName;
import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Intent;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.ImageDecoder;
import android.graphics.Paint;
import android.graphics.RectF;
import android.media.MediaScannerConnection;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Environment;
import android.os.ParcelFileDescriptor;
import android.provider.DocumentsContract;
import android.provider.MediaStore;
import android.provider.OpenableColumns;
import android.provider.Settings;
import android.system.Os;
import android.system.StructStat;
import android.text.TextUtils;
import android.webkit.MimeTypeMap;
import android.view.Gravity;
import android.view.Menu;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.PopupMenu;
import android.widget.TextView;
import android.widget.Toast;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.util.ArrayList;
import java.util.Locale;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class MainActivity extends Activity {
    private static final int PICK = 1;
    private static final int PICK_APPEND = 2;
    private static final int MENU_ADD = 1;
    private static final int MENU_REMOVE = 2;
    private static final int MENU_DELETE = 3;
    private final ExecutorService loader = Executors.newSingleThreadExecutor();
    private final ArrayList<Picture> images = new ArrayList<>();
    private TextView fileName, info;

    private static final class Picture {
        final Bitmap bitmap;
        final Uri uri;
        final String name, path, location;

        Picture(Bitmap bitmap, Uri uri, String name, String path, String location) {
            this.bitmap = bitmap;
            this.uri = uri;
            this.name = name;
            this.path = path;
            this.location = location;
        }
    }
    private Button open;
    private PhotoCanvas photo;
    private int index, generation;
    private boolean loading, closed;

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().setStatusBarColor(Color.WHITE);
        getWindow().setNavigationBarColor(Color.WHITE);
        getWindow().getDecorView().setSystemUiVisibility(
                View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(Color.WHITE);
        LinearLayout bar = new LinearLayout(this);
        bar.setGravity(Gravity.CENTER_VERTICAL);
        bar.setPadding(dp(8),0,dp(8),0);
        open = new Button(this);
        open.setText("打开图片");
        open.setOnClickListener(v -> pick(PICK));
        open.setOnLongClickListener(v -> {
            showOpenMenu();
            return true;
        });
        bar.addView(open, new LinearLayout.LayoutParams(-2, -2));
        fileName = new TextView(this);
        fileName.setTextColor(Color.DKGRAY);
        fileName.setGravity(Gravity.CENTER_VERTICAL);
        fileName.setPadding(dp(6),0,dp(6),0);
        fileName.setSingleLine(true);
        fileName.setEllipsize(TextUtils.TruncateAt.MARQUEE);
        fileName.setMarqueeRepeatLimit(-1);
        fileName.setOnClickListener(v -> copyLocation());
        fileName.setOnLongClickListener(v -> {
            openWith();
            return true;
        });
        fileName.setVisibility(View.GONE);
        bar.addView(fileName, new LinearLayout.LayoutParams(0,-1,1));
        info = new TextView(this);
        info.setTextColor(Color.DKGRAY);
        info.setText("请选择多张图片");
        info.setGravity(Gravity.END | Gravity.CENTER_VERTICAL);
        info.setSingleLine(true);
        bar.addView(info, new LinearLayout.LayoutParams(-2,-1));
        root.addView(bar,new LinearLayout.LayoutParams(-1,dp(52)));
        photo = new PhotoCanvas();
        root.addView(photo,new LinearLayout.LayoutParams(-1,0,1));
        setContentView(root);
        if (!accept(getIntent())) pick(PICK);
    }

    private int dp(float n) { return Math.round(n * getResources().getDisplayMetrics().density); }
    private void pick(int requestCode) {
        Intent intent = new Intent(Intent.ACTION_GET_CONTENT).setType("*/*");
        intent.putExtra(Intent.EXTRA_MIME_TYPES,new String[]{"image/*"});
        intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE,true);
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        startActivityForResult(Intent.createChooser(intent,"选择图片"),requestCode);
    }

    private void showOpenMenu() {
        if (loading) return;
        PopupMenu menu = new PopupMenu(this, open);
        boolean hasImage = !images.isEmpty();
        menu.getMenu().add(Menu.NONE, MENU_ADD, 0, "添加图片");
        menu.getMenu().add(Menu.NONE, MENU_REMOVE, 1, "移除图片").setEnabled(hasImage);
        menu.getMenu().add(Menu.NONE, MENU_DELETE, 2, "删除图片").setEnabled(hasImage);
        menu.setOnMenuItemClickListener(item -> {
            switch (item.getItemId()) {
                case MENU_ADD:
                    pick(PICK_APPEND);
                    return true;
                case MENU_REMOVE:
                    removeCurrent();
                    return true;
                case MENU_DELETE:
                    confirmDeleteCurrent();
                    return true;
                default:
                    return false;
            }
        });
        menu.show();
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        accept(intent);
    }

    private boolean accept(Intent intent) {
        return accept(intent, false);
    }

    @SuppressWarnings("deprecation")
    private boolean accept(Intent intent, boolean append) {
        if (intent == null) return false;
        LinkedHashSet<Uri> uris = new LinkedHashSet<>();
        if (Intent.ACTION_SEND_MULTIPLE.equals(intent.getAction())) {
            ArrayList<Uri> list = intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
            if (list != null) uris.addAll(list);
        } else if (Intent.ACTION_SEND.equals(intent.getAction())) {
            Uri uri = intent.getParcelableExtra(Intent.EXTRA_STREAM);
            if (uri != null) uris.add(uri);
        } else if (intent.getData() != null) {
            uris.add(intent.getData());
        }
        ClipData clips = intent.getClipData();
        if (clips != null) for (int i=0;i<clips.getItemCount();i++) {
            Uri uri = clips.getItemAt(i).getUri();
            if (uri != null) uris.add(uri);
        }
        if (uris.isEmpty()) return false;
        load(new ArrayList<>(uris), append);
        return true;
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request,result,data);
        if (result != RESULT_OK) return;
        if (request == PICK) accept(data, false);
        else if (request == PICK_APPEND) accept(data, true);
    }

    private static void recycle(List<Picture> list) {
        for (Picture picture:list) if (!picture.bitmap.isRecycled()) picture.bitmap.recycle();
        list.clear();
    }

    private void load(List<Uri> uris, boolean append) {
        final int token = ++generation;
        loading = true;
        open.setEnabled(false);
        info.setText("正在读取 " + uris.size() + " 张…");
        loader.execute(() -> {
            ArrayList<Picture> ready = new ArrayList<>();
            String error = null;
            try {
                for (Uri uri : uris) {
                    Bitmap bitmap = ImageDecoder.decodeBitmap(
                            ImageDecoder.createSource(getContentResolver(),uri),
                            (decoder,header,source) -> {
                                // Preserve source pixels and EXIF orientation; no resize.
                                decoder.setAllocator(ImageDecoder.ALLOCATOR_SOFTWARE);
                            });
                    ready.add(describePicture(bitmap,uri));
                }
            } catch (Exception e) {
                error = e.getMessage() == null ? e.toString() : e.getMessage();
            } catch (OutOfMemoryError e) {
                error = "内存不足，请减少一次选择的图片数量";
            }
            final String failure = error;
            runOnUiThread(() -> {
                if (closed || token != generation) { recycle(ready); return; }
                loading = false;
                open.setEnabled(true);
                if (failure != null) {
                    recycle(ready);
                    Toast.makeText(this,failure,Toast.LENGTH_LONG).show();
                    updateInfo();
                    return;
                }
                if (append) {
                    boolean wasEmpty = images.isEmpty();
                    images.addAll(ready);
                    if (wasEmpty) {
                        index = 0;
                        photo.reset();
                    }
                    updateInfo();
                    photo.invalidate();
                    return;
                }
                // The new set is fully decoded before it is displayed.
                ArrayList<Picture> old = new ArrayList<>(images);
                images.clear();
                images.addAll(ready);
                index = 0;
                photo.reset();
                updateInfo();
                // Software view draws synchronously; release the old set after swap.
                recycle(old);
            });
        });
    }

    private void removeCurrent() {
        if (loading || images.isEmpty()) return;
        removePicture(images.get(index));
    }

    private void removePicture(Picture target) {
        int pos = images.indexOf(target);
        if (pos < 0) return;
        images.remove(pos);
        if (images.isEmpty()) {
            index = 0;
            photo.reset();
        } else if (pos < index) {
            index--;
        } else if (index >= images.size()) {
            index = images.size() - 1;
        }
        updateInfo();
        photo.invalidate();
        if (!target.bitmap.isRecycled()) target.bitmap.recycle();
    }

    private void confirmDeleteCurrent() {
        if (loading || images.isEmpty()) return;
        final Picture target = images.get(index);
        new AlertDialog.Builder(this)
                .setMessage("删除？")
                .setNegativeButton("取消", null)
                .setPositiveButton("删除", (dialog, which) -> deletePicture(target))
                .show();
    }

    private void deletePicture(Picture target) {
        if (loading || images.indexOf(target) < 0) return;
        final int token = ++generation;
        loading = true;
        open.setEnabled(false);
        loader.execute(() -> {
            boolean deleted = false;
            String error = null;
            boolean needsAllFiles = false;
            try {
                String path = target.path;
                if (path == null && "content".equals(target.uri.getScheme())) {
                    path = resolveFilePath(target.uri, target.name);
                }
                if (path != null) {
                    File file = new File(path);
                    if (file.delete()) {
                        deleted = true;
                        MediaScannerConnection.scanFile(this, new String[]{path}, null, null);
                    } else if (Build.VERSION.SDK_INT >= 30 && !Environment.isExternalStorageManager()) {
                        needsAllFiles = true;
                    }
                }
                if (!deleted && "content".equals(target.uri.getScheme())) {
                    try {
                        if (DocumentsContract.isDocumentUri(this, target.uri)) {
                            deleted = DocumentsContract.deleteDocument(getContentResolver(), target.uri);
                        } else {
                            deleted = getContentResolver().delete(target.uri, null, null) > 0;
                        }
                    } catch (Exception e) {
                        error = e.getMessage() == null ? e.toString() : e.getMessage();
                    }
                }
                if (!deleted && Build.VERSION.SDK_INT >= 30 && !Environment.isExternalStorageManager()) {
                    needsAllFiles = true;
                }
            } catch (Exception e) {
                error = e.getMessage() == null ? e.toString() : e.getMessage();
            }
            final boolean ok = deleted;
            final boolean openSettings = needsAllFiles && !ok;
            final String failure = error;
            runOnUiThread(() -> {
                if (closed || token != generation) return;
                loading = false;
                open.setEnabled(true);
                if (ok) {
                    removePicture(target);
                    return;
                }
                if (openSettings) {
                    Toast.makeText(this, "请先授予所有文件访问权限", Toast.LENGTH_LONG).show();
                    openAllFilesSettings();
                    return;
                }
                Toast.makeText(this, failure == null ? "无法删除此图片" : "无法删除此图片：" + failure,
                        Toast.LENGTH_LONG).show();
            });
        });
    }

    private void openAllFilesSettings() {
        if (Build.VERSION.SDK_INT < 30) return;
        try {
            Intent intent = new Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION);
            intent.setData(Uri.parse("package:" + getPackageName()));
            startActivity(intent);
        } catch (ActivityNotFoundException e) {
            try {
                startActivity(new Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION));
            } catch (ActivityNotFoundException ignored) {
                Toast.makeText(this, "请在系统设置中授予所有文件访问权限", Toast.LENGTH_LONG).show();
            }
        }
    }

    private String readColumn(Uri uri, String column) {
        try (Cursor cursor = getContentResolver().query(uri,new String[]{column},null,null,null)) {
            int cursorIndex = cursor == null ? -1 : cursor.getColumnIndex(column);
            if (cursorIndex >= 0 && cursor.moveToFirst()) return cursor.getString(cursorIndex);
        } catch (RuntimeException ignored) {
            // Providers may not support this metadata; the original URI is still usable.
        }
        return null;
    }

    private Long readLongColumn(Uri uri, String column) {
        try (Cursor cursor = getContentResolver().query(uri, new String[]{column}, null, null, null)) {
            int cursorIndex = cursor == null ? -1 : cursor.getColumnIndex(column);
            if (cursorIndex >= 0 && cursor.moveToFirst() && !cursor.isNull(cursorIndex)) {
                return cursor.getLong(cursorIndex);
            }
        } catch (RuntimeException ignored) {
            // Providers may not support this metadata.
        }
        return null;
    }

    private boolean matchesUri(String candidate, Uri uri) {
        if (TextUtils.isEmpty(candidate) || !new File(candidate).isAbsolute()) return false;
        try {
            StructStat named = Os.stat(candidate);
            try (ParcelFileDescriptor descriptor = getContentResolver().openFileDescriptor(uri, "r")) {
                if (descriptor != null) {
                    StructStat original = Os.fstat(descriptor.getFileDescriptor());
                    return named.st_dev == original.st_dev && named.st_ino == original.st_ino;
                }
            }
        } catch (Exception ignored) {
            // Scoped storage, cloud and virtual documents may only expose a URI.
        }
        return false;
    }

    private String queryMediaData(Uri mediaUri, String selection, String[] args, Uri originalUri) {
        try (Cursor cursor = getContentResolver().query(
                mediaUri, new String[]{MediaStore.MediaColumns.DATA}, selection, args, null)) {
            if (cursor == null) return null;
            int dataIndex = cursor.getColumnIndex(MediaStore.MediaColumns.DATA);
            if (dataIndex < 0) return null;
            while (cursor.moveToNext()) {
                String candidate = cursor.getString(dataIndex);
                if (matchesUri(candidate, originalUri)) return candidate;
            }
        } catch (RuntimeException ignored) {
            // MediaStore may not be accessible or may not map this URI.
        }
        return null;
    }

    private String resolveFilePath(Uri uri, String name) {
        String direct = readColumn(uri, MediaStore.MediaColumns.DATA);
        if (matchesUri(direct, uri)) return direct;

        if (DocumentsContract.isDocumentUri(this, uri)) {
            String authority = uri.getAuthority();
            String docId;
            try {
                docId = DocumentsContract.getDocumentId(uri);
            } catch (IllegalArgumentException ignored) {
                docId = null;
            }
            if (docId != null) {
                String[] parts = docId.split(":", 2);
                if (parts.length == 2) {
                    String type = parts[0];
                    String value = parts[1];
                    if ("com.android.externalstorage.documents".equals(authority)) {
                        String candidate = "primary".equalsIgnoreCase(type)
                                ? new File(Environment.getExternalStorageDirectory(), value).getAbsolutePath()
                                : "/storage/" + type + "/" + value;
                        if (matchesUri(candidate, uri)) return candidate;
                    } else if ("com.android.providers.media.documents".equals(authority)) {
                        Uri mediaUri = null;
                        if ("image".equals(type)) mediaUri = MediaStore.Images.Media.EXTERNAL_CONTENT_URI;
                        else if ("video".equals(type)) mediaUri = MediaStore.Video.Media.EXTERNAL_CONTENT_URI;
                        else if ("audio".equals(type)) mediaUri = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI;
                        else if ("document".equals(type)) mediaUri = MediaStore.Files.getContentUri("external");
                        if (mediaUri != null) {
                            String found = queryMediaData(mediaUri,
                                    MediaStore.MediaColumns._ID + "=?", new String[]{value}, uri);
                            if (found != null) return found;
                        }
                    }
                }
            }
        }

        String last = uri.getLastPathSegment();
        if (last != null) {
            String id = last;
            int colon = id.lastIndexOf(':');
            if (colon >= 0) id = id.substring(colon + 1);
            if (!id.isEmpty() && TextUtils.isDigitsOnly(id)) {
                String found = queryMediaData(MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                        MediaStore.MediaColumns._ID + "=?", new String[]{id}, uri);
                if (found != null) return found;
            }
        }

        if (!TextUtils.isEmpty(name)) {
            Long size = readLongColumn(uri, OpenableColumns.SIZE);
            if (size != null && size > 0) {
                String found = queryMediaData(MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                        MediaStore.MediaColumns.DISPLAY_NAME + "=? AND " + MediaStore.MediaColumns.SIZE + "=?",
                        new String[]{name, String.valueOf(size)}, uri);
                if (found != null) return found;
            } else {
                String found = queryMediaData(MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                        MediaStore.MediaColumns.DISPLAY_NAME + "=?", new String[]{name}, uri);
                if (found != null) return found;
            }
        }
        return null;
    }

    private Picture describePicture(Bitmap bitmap, Uri uri) {
        String path = null;
        String name = null;
        if ("file".equals(uri.getScheme())) {
            path = uri.getPath();
        } else if ("content".equals(uri.getScheme())) {
            name = readColumn(uri,OpenableColumns.DISPLAY_NAME);
            path = resolveFilePath(uri, name);
        }
        if (TextUtils.isEmpty(name) && path != null) name = new File(path).getName();
        if (TextUtils.isEmpty(name)) name = "未提供文件名";
        return new Picture(bitmap,uri,name,path,path == null ? uri.toString() : path);
    }

    private void copyLocation() {
        if (images.isEmpty()) return;
        Picture picture = images.get(index);
        ClipboardManager clipboard = getSystemService(ClipboardManager.class);
        if (clipboard == null) return;
        clipboard.setPrimaryClip(ClipData.newPlainText(picture.name,picture.location));
        if (Build.VERSION.SDK_INT < 33) Toast.makeText(this,"已复制",Toast.LENGTH_SHORT).show();
    }

    private void openWith() {
        if (images.isEmpty()) return;
        Uri uri = images.get(index).uri;
        try {
            if ("file".equals(uri.getScheme())) {
                uri = new Uri.Builder().scheme("content")
                        .authority(getPackageName()+".original-image")
                        .appendPath(new File(uri.getPath()).getCanonicalPath()).build();
            }
            if (!"content".equals(uri.getScheme())) {
                Toast.makeText(this,"无法将此来源交给其他应用",Toast.LENGTH_SHORT).show();
                return;
            }
            String mime;
            try { mime = getContentResolver().getType(uri); }
            catch (RuntimeException ignored) { mime = null; }
            if (mime == null || !mime.startsWith("image/")) mime = "image/*";
            Intent view = new Intent(Intent.ACTION_VIEW).setDataAndType(uri,mime);
            view.setClipData(ClipData.newRawUri("图片",uri));
            view.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
            Intent chooser = Intent.createChooser(view,"用…打开");
            chooser.putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS,new ComponentName[]{
                    new ComponentName(this,MainActivity.class)
            });
            startActivity(chooser);
        } catch (ActivityNotFoundException | SecurityException | IOException e) {
            Toast.makeText(this,"无法用其他应用打开此图片",Toast.LENGTH_SHORT).show();
        }
    }

    private void updateInfo() {
        if (images.isEmpty()) {
            fileName.setVisibility(View.GONE);
            info.setText("请选择多张图片");
            return;
        }
        Picture picture = images.get(index);
        fileName.setSelected(false);
        fileName.setText(picture.name);
        fileName.setVisibility(View.VISIBLE);
        fileName.setSelected(true);
        Bitmap b = picture.bitmap;
        info.setText((index+1)+"/"+images.size()+"  "+b.getWidth()+"×"+b.getHeight());
    }

    /** Non-exported; Android grants the selected app read access to one exact URI. */
    public static final class OriginalImageProvider extends ContentProvider {
        @Override public boolean onCreate() { return true; }

        private File file(Uri uri) {
            List<String> segments = uri.getPathSegments();
            if (segments.size() != 1) throw new IllegalArgumentException("Invalid image URI");
            File original = new File(segments.get(0));
            if (!original.isAbsolute()) throw new IllegalArgumentException("Invalid image path");
            return original;
        }

        @Override public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
            if (!"r".equals(mode)) throw new FileNotFoundException("Read only");
            return ParcelFileDescriptor.open(file(uri),ParcelFileDescriptor.MODE_READ_ONLY);
        }

        @Override public String getType(Uri uri) {
            String name = file(uri).getName();
            int dot = name.lastIndexOf('.');
            String type = dot < 0 ? null : MimeTypeMap.getSingleton()
                    .getMimeTypeFromExtension(name.substring(dot+1).toLowerCase(Locale.ROOT));
            return type == null || !type.startsWith("image/") ? "image/*" : type;
        }

        @Override public Cursor query(Uri uri, String[] projection, String selection,
                String[] args, String order) {
            File original = file(uri);
            String[] columns = projection != null ? projection :
                    new String[]{OpenableColumns.DISPLAY_NAME,OpenableColumns.SIZE};
            MatrixCursor cursor = new MatrixCursor(columns,1);
            MatrixCursor.RowBuilder row = cursor.newRow();
            for (String column : columns) {
                if (OpenableColumns.DISPLAY_NAME.equals(column)) row.add(original.getName());
                else if (OpenableColumns.SIZE.equals(column)) row.add(original.length());
                else row.add(null);
            }
            return cursor;
        }

        @Override public Uri insert(Uri uri, ContentValues values) {
            throw new UnsupportedOperationException();
        }
        @Override public int update(Uri uri, ContentValues values, String selection, String[] args) {
            throw new UnsupportedOperationException();
        }
        @Override public int delete(Uri uri, String selection, String[] args) {
            throw new UnsupportedOperationException();
        }
    }

    private void next() {
        if (loading || images.isEmpty()) return;
        index = (index + 1) % images.size();
        updateInfo();
        photo.invalidate(); // same transform, no animation and no decoding
    }

    @Override protected void onDestroy() {
        closed = true;
        generation++;
        loader.shutdownNow();
        recycle(images);
        super.onDestroy();
    }

    private final class PhotoCanvas extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG | Paint.FILTER_BITMAP_FLAG);
        private final RectF dest = new RectF();
        private final int slop = ViewConfiguration.get(MainActivity.this).getScaledTouchSlop();
        // Port of MusicCardX inline preview: zoom is relative to contain fit;
        // the center-relative translation remains unchanged between images.
        private float zoom=1f, dx=0f, dy=0f;
        private float downX,downY,lastX,lastY,lastSpan;
        private boolean moved,multi;
        PhotoCanvas() {
            super(MainActivity.this);
            setBackgroundColor(Color.WHITE);
            setLayerType(View.LAYER_TYPE_SOFTWARE,null);
            setClickable(true);
            setContentDescription("图片，轻触下一张，拖动和双指缩放");
        }
        void reset() { zoom=1f; dx=dy=0f; invalidate(); }
        @Override protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            if (images.isEmpty()) return;
            Bitmap b=images.get(index).bitmap;
            float fit=Math.min(getWidth()/(float)b.getWidth(),getHeight()/(float)b.getHeight());
            float w=b.getWidth()*fit*zoom, h=b.getHeight()*fit*zoom;
            float cx=getWidth()/2f+dx,cy=getHeight()/2f+dy;
            dest.set(cx-w/2,cy-h/2,cx+w/2,cy+h/2);
            canvas.drawBitmap(b,null,dest,paint);
        }
        private void transform(float x,float y,float factor) {
            float next=Math.max(1f,Math.min(8f,zoom*factor));
            float ratio=next/zoom;
            float cx=getWidth()/2f,cy=getHeight()/2f;
            dx=x-cx-(lastX-cx-dx)*ratio;
            dy=y-cy-(lastY-cy-dy)*ratio;
            zoom=next;
            invalidate();
        }
        private void geometry(MotionEvent e,int skip) {
            int a=-1,b=-1;
            for(int i=0;i<e.getPointerCount();i++){
                if(i==skip) continue;
                if(a<0) a=i; else {b=i;break;}
            }
            if(a<0)return;
            lastX=e.getX(a);lastY=e.getY(a);lastSpan=0f;
            if(b>=0){
                lastSpan=(float)Math.hypot(e.getX(b)-lastX,e.getY(b)-lastY);
                lastX=(lastX+e.getX(b))/2;lastY=(lastY+e.getY(b))/2;
            }
        }
        @Override public boolean performClick() {
            super.performClick();
            next();
            return true;
        }
        @Override public boolean onTouchEvent(MotionEvent e) {
            switch(e.getActionMasked()){
                case MotionEvent.ACTION_DOWN:
                    downX=lastX=e.getX();downY=lastY=e.getY();
                    lastSpan=0;moved=false;multi=false;
                    return true;
                case MotionEvent.ACTION_POINTER_DOWN:
                    multi=true;moved=true;geometry(e,-1);
                    return true;
                case MotionEvent.ACTION_POINTER_UP:
                    geometry(e,e.getActionIndex());return true;
                case MotionEvent.ACTION_MOVE:
                    if(e.getPointerCount()>=2){
                        float x=(e.getX(0)+e.getX(1))/2;
                        float y=(e.getY(0)+e.getY(1))/2;
                        float span=(float)Math.hypot(e.getX(1)-e.getX(0),e.getY(1)-e.getY(0));
                        transform(x,y,lastSpan>0.001f?span/lastSpan:1f);
                        lastX=x;lastY=y;lastSpan=span;
                        multi=true;moved=true;
                    }else{
                        float x=e.getX(),y=e.getY();
                        if(moved || Math.hypot(x-downX,y-downY)>slop){
                            transform(x,y,1f);
                            moved=true;
                            lastX=x;lastY=y;
                        }
                    }
                    return true;
                case MotionEvent.ACTION_UP:
                    if(!moved&&!multi&&Math.hypot(e.getX()-downX,e.getY()-downY)<=slop)
                        performClick();
                    return true;
                case MotionEvent.ACTION_CANCEL:return true;
                default:return true;
            }
        }
    }
}
