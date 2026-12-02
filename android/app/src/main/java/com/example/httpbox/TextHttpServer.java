package com.example.httpbox;

import android.util.Log;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;

/**
 * Minimal HTTP/1.1 server that returns the current text for every GET/HEAD request.
 */
public final class TextHttpServer {

    private static final String TAG = "TextHttpServer";

    private volatile String text = "";
    private volatile boolean running;
    private volatile int boundPort = -1;
    private ServerSocket serverSocket;
    private Thread acceptThread;

    public synchronized boolean start(int requestedPort) {
        if (running) {
            return true;
        }
        try {
            serverSocket = new ServerSocket(requestedPort);
        } catch (IOException e) {
            Log.e(TAG, "Unable to bind port " + requestedPort, e);
            return false;
        }
        boundPort = serverSocket.getLocalPort();
        running = true;
        acceptThread = new Thread(this::acceptLoop, "http-accept");
        acceptThread.start();
        return true;
    }

    public synchronized void stop() {
        running = false;
        if (serverSocket != null) {
            try {
                serverSocket.close();
            } catch (IOException e) {
                Log.w(TAG, "Error closing server socket", e);
            }
            serverSocket = null;
        }
        boundPort = -1;
        acceptThread = null;
    }

    public boolean isRunning() {
        return running;
    }

    /** Actual port the server is listening on, or {@code -1} when stopped. */
    public int getPort() {
        return boundPort;
    }

    public void setText(String text) {
        this.text = text == null ? "" : text;
    }

    private void acceptLoop() {
        ServerSocket socket = serverSocket;
        while (running && socket != null) {
            try (Socket client = socket.accept()) {
                handle(client);
            } catch (IOException e) {
                if (running) {
                    Log.w(TAG, "Connection failed", e);
                }
            }
        }
    }

    private void handle(Socket socket) throws IOException {
        socket.setSoTimeout(5000);
        BufferedReader reader = new BufferedReader(
                new InputStreamReader(socket.getInputStream(), StandardCharsets.ISO_8859_1));

        String requestLine = reader.readLine();
        if (requestLine == null) {
            return;
        }
        // Drain the request headers.
        String line;
        while ((line = reader.readLine()) != null && !line.isEmpty()) {
            // Ignored.
        }

        String[] parts = requestLine.split(" ");
        String method = parts.length > 0 ? parts[0] : "";
        if (!"GET".equals(method) && !"HEAD".equals(method)) {
            writeResponse(socket, "405 Method Not Allowed", "text/plain; charset=utf-8",
                    "Method not allowed\n".getBytes(StandardCharsets.UTF_8), false);
            return;
        }

        byte[] body = text.getBytes(StandardCharsets.UTF_8);
        writeResponse(socket, "200 OK", "text/plain; charset=utf-8", body,
                "HEAD".equals(method));
    }

    private static void writeResponse(Socket socket, String status, String contentType,
            byte[] body, boolean headOnly) throws IOException {
        String header = "HTTP/1.1 " + status + "\r\n"
                + "Content-Type: " + contentType + "\r\n"
                + "Content-Length: " + body.length + "\r\n"
                + "Cache-Control: no-store\r\n"
                + "Connection: close\r\n"
                + "\r\n";
        OutputStream out = socket.getOutputStream();
        out.write(header.getBytes(StandardCharsets.US_ASCII));
        if (!headOnly) {
            out.write(body);
        }
        out.flush();
    }
}
