// SPDX-License-Identifier: LGPL-3.0-or-later
package com.iqonli.mcxviewer;

import android.app.Activity;
import android.content.ClipData;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.ImageDecoder;
import android.graphics.Paint;
import android.graphics.RectF;
import android.net.Uri;
import android.os.Bundle;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class MainActivity extends Activity {
    private static final int PICK = 1;
    private final ExecutorService loader = Executors.newSingleThreadExecutor();
    private final ArrayList<Bitmap> images = new ArrayList<>();
    private TextView info;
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
        open.setOnClickListener(v -> pick());
        bar.addView(open, new LinearLayout.LayoutParams(-2, -2));
        info = new TextView(this);
        info.setTextColor(Color.DKGRAY);
        info.setText("请选择多张图片");
        info.setGravity(Gravity.END | Gravity.CENTER_VERTICAL);
        bar.addView(info, new LinearLayout.LayoutParams(0,-1,1));
        root.addView(bar,new LinearLayout.LayoutParams(-1,dp(52)));
        photo = new PhotoCanvas();
        root.addView(photo,new LinearLayout.LayoutParams(-1,0,1));
        setContentView(root);
        if (!accept(getIntent())) pick();
    }

    private int dp(float n) { return Math.round(n * getResources().getDisplayMetrics().density); }
    private void pick() {
        Intent intent = new Intent(Intent.ACTION_GET_CONTENT).setType("*/*");
        intent.putExtra(Intent.EXTRA_MIME_TYPES,new String[]{"image/*"});
        intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE,true);
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        startActivityForResult(Intent.createChooser(intent,"选择图片"),PICK);
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        accept(intent);
    }

    @SuppressWarnings("deprecation")
    private boolean accept(Intent intent) {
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
        load(new ArrayList<>(uris));
        return true;
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request,result,data);
        if (request == PICK && result == RESULT_OK) accept(data);
    }

    private static void recycle(List<Bitmap> list) {
        for (Bitmap bitmap:list) if (!bitmap.isRecycled()) bitmap.recycle();
        list.clear();
    }

    private void load(List<Uri> uris) {
        final int token = ++generation;
        loading = true;
        open.setEnabled(false);
        info.setText("正在读取 " + uris.size() + " 张…");
        loader.execute(() -> {
            ArrayList<Bitmap> ready = new ArrayList<>();
            String error = null;
            try {
                for (Uri uri : uris) {
                    Bitmap bitmap = ImageDecoder.decodeBitmap(
                            ImageDecoder.createSource(getContentResolver(),uri),
                            (decoder,header,source) -> {
                                // Preserve source pixels and EXIF orientation; no resize.
                                decoder.setAllocator(ImageDecoder.ALLOCATOR_SOFTWARE);
                            });
                    ready.add(bitmap);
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
                // The new set is fully decoded before it is displayed.
                ArrayList<Bitmap> old = new ArrayList<>(images);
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

    private void updateInfo() {
        if (images.isEmpty()) { info.setText("请选择多张图片"); return; }
        Bitmap b = images.get(index);
        info.setText((index+1)+"/"+images.size()+"  "+b.getWidth()+"×"+b.getHeight());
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
            Bitmap b=images.get(index);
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
