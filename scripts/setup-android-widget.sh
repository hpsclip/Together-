#!/usr/bin/env bash
set -euo pipefail
ROOT="android/app/src/main"
PKG="$ROOT/java/com/together/app/widget"
mkdir -p "$PKG" "$ROOT/res/layout" "$ROOT/res/xml" "$ROOT/res/drawable"
cat > "$PKG/TogetherWidgetPlugin.java" <<'JAVA'
package com.together.app.widget;
import android.appwidget.AppWidgetManager;
import android.content.ComponentName;
import android.content.Context;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import android.util.Base64;
import java.io.FileOutputStream;
import java.io.File;
@CapacitorPlugin(name = "TogetherWidget")
public class TogetherWidgetPlugin extends Plugin {
 @PluginMethod public void update(PluginCall call) {
  String date=call.getString("date",""), names=call.getString("names","Together"), caption=call.getString("caption","");
  if(date==null||date.isEmpty()){call.reject("A relationship date is required");return;}
  Context c=getContext();
  String photo=call.getString("photo","");
  if(photo!=null && photo.startsWith("data:image/")){try{byte[] bytes=Base64.decode(photo.substring(photo.indexOf(",")+1),Base64.DEFAULT);File target=new File(c.getFilesDir(),"together_widget_photo.jpg");try(FileOutputStream out=new FileOutputStream(target)){out.write(bytes);}c.getSharedPreferences("together_widget",Context.MODE_PRIVATE).edit().putString("photo",target.getAbsolutePath()).apply();}catch(Exception e){call.reject("Could not save widget photo",e);return;}}
  else if("__remove__".equals(photo)){File old=new File(c.getFilesDir(),"together_widget_photo.jpg");if(old.exists())old.delete();c.getSharedPreferences("together_widget",Context.MODE_PRIVATE).edit().remove("photo").apply();}
  c.getSharedPreferences("together_widget",Context.MODE_PRIVATE).edit().putString("date",date).putString("names",names).putString("caption",caption).apply();
  AppWidgetManager m=AppWidgetManager.getInstance(c);
  int[] ids=m.getAppWidgetIds(new ComponentName(c,TogetherWidgetProvider.class));
  for(int id:ids)TogetherWidgetProvider.update(c,m,id);
  JSObject r=new JSObject();r.put("updated",ids.length);call.resolve(r);
 }
}
JAVA
cat > "$PKG/TogetherWidgetProvider.java" <<'JAVA'
package com.together.app.widget;
import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.widget.RemoteViews;
import android.widget.ImageView;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import com.together.app.R;
import java.time.LocalDate;
import java.time.temporal.ChronoUnit;
public class TogetherWidgetProvider extends AppWidgetProvider {
 @Override public void onUpdate(Context c,AppWidgetManager m,int[] ids){for(int id:ids)update(c,m,id);}
 static void update(Context c,AppWidgetManager m,int id){
  SharedPreferences p=c.getSharedPreferences("together_widget",Context.MODE_PRIVATE);
  String date=p.getString("date",""),names=p.getString("names","Together"),caption=p.getString("caption",""),photo=p.getString("photo","");
  String count="Open Together";
  try{if(!date.isEmpty())count=String.format("%,d days",Math.max(0,ChronoUnit.DAYS.between(LocalDate.parse(date),LocalDate.now())));}catch(Exception ignored){}
  RemoteViews v=new RemoteViews(c.getPackageName(),R.layout.widget_together);
  v.setTextViewText(R.id.widget_names,names);v.setTextViewText(R.id.widget_days,count);
  v.setTextViewText(R.id.widget_caption,caption.isEmpty()?"of being together ♡":caption);
  v.setImageViewScaleType(R.id.widget_photo,ImageView.ScaleType.CENTER_CROP);
  if(!photo.isEmpty()){BitmapFactory.Options opts=new BitmapFactory.Options();opts.inJustDecodeBounds=true;BitmapFactory.decodeFile(photo,opts);int sample=1;while(opts.outWidth/sample>640||opts.outHeight/sample>640)sample*=2;opts.inJustDecodeBounds=false;opts.inSampleSize=sample;Bitmap bitmap=BitmapFactory.decodeFile(photo,opts);if(bitmap!=null)v.setImageViewBitmap(R.id.widget_photo,bitmap);}
  Intent launch=c.getPackageManager().getLaunchIntentForPackage(c.getPackageName());
  if(launch!=null){PendingIntent pi=PendingIntent.getActivity(c,0,launch,PendingIntent.FLAG_UPDATE_CURRENT|PendingIntent.FLAG_IMMUTABLE);v.setOnClickPendingIntent(R.id.widget_root,pi);}
  m.updateAppWidget(id,v);
 }
}
JAVA
cat > "$ROOT/res/layout/widget_together.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<FrameLayout xmlns:android="http://schemas.android.com/apk/res/android" android:id="@+id/widget_root" android:layout_width="match_parent" android:layout_height="match_parent" android:background="@drawable/widget_together_bg">
 <ImageView android:id="@+id/widget_photo" android:layout_width="match_parent" android:layout_height="match_parent" android:scaleType="centerCrop" android:contentDescription="Together widget background photo"/>
 <View android:layout_width="match_parent" android:layout_height="match_parent" android:background="#66000000"/>
 <LinearLayout android:layout_width="match_parent" android:layout_height="match_parent" android:orientation="vertical" android:gravity="center_vertical" android:padding="16dp">
  <TextView android:id="@+id/widget_names" android:layout_width="match_parent" android:layout_height="wrap_content" android:text="Together" android:textColor="#FFFFFFFF" android:textSize="14sp" android:textStyle="bold" android:maxLines="1" android:ellipsize="end"/>
  <TextView android:id="@+id/widget_days" android:layout_width="match_parent" android:layout_height="wrap_content" android:layout_marginTop="5dp" android:text="0 days" android:textColor="#FFFFFFFF" android:textSize="30sp" android:textStyle="bold" android:maxLines="1" android:ellipsize="end"/>
  <TextView android:id="@+id/widget_caption" android:layout_width="match_parent" android:layout_height="wrap_content" android:layout_marginTop="2dp" android:text="of being together ♡" android:textColor="#FFFFFFFF" android:textSize="12sp" android:maxLines="1" android:ellipsize="end"/>
 </LinearLayout>
</FrameLayout>
XML
cat > "$ROOT/res/drawable/widget_together_bg.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle"><solid android:color="#F6E9F0"/><corners android:radius="20dp"/></shape>
XML
cat > "$ROOT/res/xml/widget_together_info.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<appwidget-provider xmlns:android="http://schemas.android.com/apk/res/android" android:minWidth="150dp" android:minHeight="90dp" android:targetCellWidth="2" android:targetCellHeight="1" android:updatePeriodMillis="0" android:initialLayout="@layout/widget_together" android:resizeMode="horizontal|vertical" android:widgetCategory="home_screen" android:description="@string/widget_together_description"/>
XML
cat > "$ROOT/java/com/together/app/MainActivity.java" <<'JAVA'
package com.together.app;
import com.getcapacitor.BridgeActivity;
import com.together.app.widget.TogetherWidgetPlugin;
public class MainActivity extends BridgeActivity {
 @Override public void onCreate(android.os.Bundle savedInstanceState) {
  registerPlugin(TogetherWidgetPlugin.class);
  super.onCreate(savedInstanceState);
 }
}
JAVA
python3 - <<'PY'
from pathlib import Path
manifest = Path("android/app/src/main/AndroidManifest.xml")
s = manifest.read_text()
if "TogetherWidgetProvider" not in s:
    receiver = """        <receiver
            android:name="com.together.app.widget.TogetherWidgetProvider"
            android:label="Together"
            android:exported="true">
            <intent-filter>
                <action android:name="android.appwidget.action.APPWIDGET_UPDATE" />
            </intent-filter>
            <meta-data
                android:name="android.appwidget.provider"
                android:resource="@xml/widget_together_info" />
        </receiver>
    </application>"""
    s = s.replace("</application>", receiver)
manifest.write_text(s)
strings = Path("android/app/src/main/res/values/strings.xml")
s = strings.read_text()
if "widget_together_description" not in s:
    s = s.replace("</resources>", """    <string name="widget_together_description">Shows your days together and opens Together when tapped.</string>
</resources>""")
strings.write_text(s)
PY
