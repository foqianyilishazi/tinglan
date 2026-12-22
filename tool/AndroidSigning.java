// Run from the project root with JDK 17+: java tool/AndroidSigning.java
// Uses an existing keystore. No credential files or global shell settings.
import java.awt.*;
import java.io.IOException;
import java.nio.file.*;
import java.security.*;
import java.security.cert.X509Certificate;
import java.util.*;
import java.util.concurrent.CancellationException;
import javax.swing.*;

class AndroidSigning {
    static final String TITLE = "听澜 · Android 正式签名";
    static final String PREFIX = "OPENM_ANDROID_";

    static char[] password(String label) {
        JPasswordField field = new JPasswordField(28);
        int choice = JOptionPane.showConfirmDialog(null, new Object[]{label, field},
                TITLE, JOptionPane.OK_CANCEL_OPTION, JOptionPane.PLAIN_MESSAGE);
        char[] value = field.getPassword();
        field.setText("");
        if (choice != JOptionPane.OK_OPTION) {
            Arrays.fill(value, '\0');
            throw new CancellationException();
        }
        return value;
    }

    static Process configure(Path store, char[] storePass, String format) throws Exception {
        KeyStore keys = KeyStore.getInstance(store.toFile(), storePass);
        var aliases = new ArrayList<String>();
        for (String name : Collections.list(keys.aliases())) {
            if (keys.entryInstanceOf(name, KeyStore.PrivateKeyEntry.class)
                    && !name.equalsIgnoreCase("androiddebugkey")) aliases.add(name);
        }
        if (aliases.isEmpty()) throw new KeyStoreException();
        String alias = aliases.size() == 1 ? aliases.get(0) : (String) JOptionPane.showInputDialog(
                null, "请选择听澜的正式签名别名", TITLE, JOptionPane.QUESTION_MESSAGE,
                null, aliases.toArray(), aliases.get(0));
        if (alias == null) throw new CancellationException();
        X509Certificate cert = (X509Certificate) keys.getCertificate(alias);
        cert.checkValidity();
        String owner = cert.getSubjectX500Principal().getName();
        if (owner.toLowerCase(Locale.ROOT).contains("cn=android debug")) throw new KeyStoreException();
        String digest = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(cert.getEncoded()));
        var info = new JTextArea("密钥库：" + store.getFileName() + "\n别名：" + alias + "\n证书：" + owner
                + "\nSHA-256：\n" + digest.substring(0, 32) + "\n" + digest.substring(32)
                + "\n\n请与受信任的签名记录核对。若不是听澜正式密钥或无法确认，请取消。"
                + "\n仅在本机打包，不上传，不保存密码。");
        info.setEditable(false);
        if (JOptionPane.showOptionDialog(null, info, TITLE, JOptionPane.DEFAULT_OPTION,
                JOptionPane.QUESTION_MESSAGE, null, new String[]{"取消", "已核对，开始签名"}, "取消") != 1)
            throw new CancellationException();
        char[] keyPass = storePass.clone();
        try {
            try {
                keys.getKey(alias, keyPass);
            } catch (UnrecoverableKeyException separate) {
                Arrays.fill(keyPass, '\0');
                keyPass = password("此别名使用独立密码，请输入密钥密码（不是密钥库密码）");
                keys.getKey(alias, keyPass);
            }
            ProcessBuilder build = new ProcessBuilder("/bin/bash", "tool/package-android-release.sh", format);
            var env = build.environment();
            env.put(PREFIX + "STORE_FILE", store.toString());
            env.put(PREFIX + "STORE_PASSWORD", new String(storePass));
            env.put(PREFIX + "KEY_ALIAS", alias);
            env.put(PREFIX + "KEY_PASSWORD", new String(keyPass));
            env.put(PREFIX + "CERT_SHA256", digest);
            build.redirectOutput(ProcessBuilder.Redirect.DISCARD);
            build.redirectError(ProcessBuilder.Redirect.DISCARD);
            return build.start();
        } finally {
            Arrays.fill(keyPass, '\0');
        }
    }

    static int run(String[] args) throws Exception {
        String format = args.length == 0 ? "apk" : args[0];
        if (args.length > 2 || !(format.equals("apk") || format.equals("aab"))) {
            System.err.println("Usage: java tool/AndroidSigning.java [apk|aab] [keystore]");
            return 2;
        }
        Path root = Path.of("").toRealPath();
        if (!Files.isRegularFile(root.resolve("tool/package-android-release.sh"))) return 2;
        Path store;
        if (args.length == 2) {
            store = Path.of(args[1]).toRealPath();
        } else {
            FileDialog picker = new FileDialog((Frame) null, "选择听澜已有的正式密钥库（.jks / .keystore / .p12）", FileDialog.LOAD);
            picker.setVisible(true);
            var files = picker.getFiles();
            picker.dispose();
            if (files.length != 1) throw new CancellationException();
            store = files[0].toPath().toRealPath();
        }
        if (!Files.isRegularFile(store) || store.startsWith(root)
                || store.getFileName().toString().equalsIgnoreCase("debug.keystore")) {
            System.err.println("请选项目目录外的非调试密钥库。");
            return 2;
        }
        char[] pass = password("签名 " + format.toUpperCase(java.util.Locale.ROOT) + " · " + store.getFileName() + "，请输入密钥库密码");
        Process process;
        try {
            if (pass.length == 0) throw new UnrecoverableKeyException();
            process = configure(store, pass, format);
        } finally {
            Arrays.fill(pass, '\0');
        }
        System.out.println("已确认签名证书，正在本机打包并验签。");
        int code = process.waitFor();
        System.out.println(code == 0 ? format + " 正式打包及证书验证通过。" : "打包或验签失败，未确认正式包。");
        return code;
    }

    public static void main(String[] args) {
        int code = 1;
        try {
            code = run(args);
        } catch (CancellationException e) {
            System.out.println("已取消，未签名。");
            code = 2;
        } catch (UnrecoverableKeyException e) {
            System.err.println("密钥密码不正确或密钥不可用。");
        } catch (IOException e) {
            System.err.println("无法打开密钥库或启动构建，请检查文件和密钥库密码。");
        } catch (GeneralSecurityException e) {
            System.err.println("未找到有效的非调试私钥证书，请核对所选密钥库。");
        } catch (Exception e) {
            System.err.println("配置未完成：" + e.getClass().getSimpleName());
        }
        System.exit(code);
    }
}
