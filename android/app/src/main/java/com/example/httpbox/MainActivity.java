package com.example.httpbox;

import android.graphics.Bitmap;
import android.os.Bundle;
import android.view.View;
import android.view.inputmethod.InputMethodManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.ImageView;
import android.widget.TextView;
import android.widget.Toast;

import androidx.activity.ComponentActivity;

import com.google.zxing.WriterException;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.net.SocketException;
import java.util.Enumeration;

public class MainActivity extends ComponentActivity {

    private static final int EPHEMERAL_PORT = 0;
    private static final int QR_SIZE_PX = 512;

    private final TextHttpServer server = new TextHttpServer();

    private EditText inputText;
    private Button serveButton;
    private TextView statusText;
    private TextView urlText;
    private ImageView qrImage;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_main);

        inputText = findViewById(R.id.inputText);
        serveButton = findViewById(R.id.serveButton);
        statusText = findViewById(R.id.statusText);
        urlText = findViewById(R.id.urlText);
        qrImage = findViewById(R.id.qrImage);

        serveButton.setOnClickListener(view -> serve());
    }

    @Override
    protected void onDestroy() {
        server.stop();
        super.onDestroy();
    }

    private void serve() {
        String text = inputText.getText().toString().trim();
        if (text.isEmpty()) {
            statusText.setText(R.string.nothing_to_serve);
            Toast.makeText(this, R.string.nothing_to_serve, Toast.LENGTH_SHORT).show();
            return;
        }

        server.setText(text);
        if (!server.isRunning() && !server.start(EPHEMERAL_PORT)) {
            statusText.setText(R.string.server_start_failed);
            Toast.makeText(this, R.string.server_start_failed, Toast.LENGTH_SHORT).show();
            return;
        }

        String ip = getLocalIpv4Address();
        if (ip == null) {
            statusText.setText(R.string.no_network);
            urlText.setText("");
            qrImage.setImageDrawable(null);
            return;
        }

        String url = "http://" + ip + ":" + server.getPort() + "/";
        try {
            Bitmap qrCode = QrCodeGenerator.generate(url, QR_SIZE_PX);
            qrImage.setImageBitmap(qrCode);
            qrImage.setContentDescription(getString(R.string.qr_description, url));
        } catch (WriterException e) {
            qrImage.setImageDrawable(null);
            statusText.setText(R.string.qr_failed);
            urlText.setText(url);
            return;
        }

        urlText.setText(url);
        statusText.setText(getString(R.string.serving_format, text));
        hideKeyboard();
    }

    private void hideKeyboard() {
        View focused = getCurrentFocus();
        if (focused == null) {
            return;
        }
        InputMethodManager imm = getSystemService(InputMethodManager.class);
        if (imm != null) {
            imm.hideSoftInputFromWindow(focused.getWindowToken(), 0);
        }
    }

    private static String getLocalIpv4Address() {
        try {
            String fallback = null;
            Enumeration<NetworkInterface> interfaces = NetworkInterface.getNetworkInterfaces();
            while (interfaces != null && interfaces.hasMoreElements()) {
                NetworkInterface networkInterface = interfaces.nextElement();
                if (!networkInterface.isUp() || networkInterface.isLoopback()) {
                    continue;
                }
                String name = networkInterface.getName();
                Enumeration<InetAddress> addresses = networkInterface.getInetAddresses();
                while (addresses.hasMoreElements()) {
                    InetAddress address = addresses.nextElement();
                    if (address instanceof Inet4Address && !address.isLoopbackAddress()) {
                        if (name.startsWith("wlan") || name.startsWith("eth")) {
                            return address.getHostAddress();
                        }
                        if (fallback == null) {
                            fallback = address.getHostAddress();
                        }
                    }
                }
            }
            return fallback;
        } catch (SocketException e) {
            return null;
        }
    }
}
