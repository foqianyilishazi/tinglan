// JDK 17+, Android Gradle Plugin's AAPT2 protobuf classes (see verify-android-bundle.sh).
import com.android.aapt.Resources.XmlElement;
import com.android.aapt.Resources.XmlNode;
import java.io.OutputStream;
import java.security.MessageDigest;
import java.security.cert.X509Certificate;
import java.util.*;
import java.util.jar.JarFile;

class VerifyBundle {
    static void require(boolean ok, String reason) {
        if (!ok) throw new IllegalArgumentException(reason);
    }

    static String attribute(XmlElement element, String name) {
        String ns = name.equals("package") ? "" : "http://schemas.android.com/apk/res/android";
        for (var attr : element.getAttributeList()) {
            if (!attr.getName().equals(name) || !attr.getNamespaceUri().equals(ns)) continue;
            var item = attr.getCompiledItem();
            if (item.hasPrim()) {
                var value = item.getPrim();
                if (value.hasIntDecimalValue()) return Integer.toString(value.getIntDecimalValue());
                if (value.hasBooleanValue()) return Boolean.toString(value.getBooleanValue());
            }
            return item.hasStr() ? item.getStr().getValue() : attr.getValue();
        }
        return null;
    }

    static void manifest(JarFile jar, String version) throws Exception {
        var entry = jar.getJarEntry("base/manifest/AndroidManifest.xml");
        require(entry != null && entry.getSize() > 0 && entry.getSize() < 8_388_608, "Invalid manifest");
        try (var input = jar.getInputStream(entry)) {
            var root = XmlNode.parseFrom(input).getElement();
            require(root.getName().equals("manifest") && "app.openm.openm".equals(attribute(root, "package")), "Wrong app");
            require(version.equals(attribute(root, "versionName") + "+" + attribute(root, "versionCode")), "Wrong version");
            var apps = root.getChildList().stream().map(XmlNode::getElement)
                    .filter(e -> e.getName().equals("application")).toList();
            require(apps.size() == 1, "Missing application");
            for (String flag : List.of("debuggable", "testOnly")) {
                var value = attribute(apps.get(0), flag);
                require(value == null || value.equals("false"), "Invalid " + flag);
            }
        }
    }

    public static void main(String[] args) throws Exception {
        String expected = System.getenv("OPENM_ANDROID_CERT_SHA256");
        require(expected != null && expected.matches("[a-fA-F0-9]{64}"), "Missing trusted certificate SHA-256");
        try (var jar = new JarFile(args[0], true)) {
            manifest(jar, args[1]);
            require(jar.getJarEntry("BundleConfig.pb") != null, "Missing BundleConfig");
            for (String lib : List.of("libapp.so", "libflutter.so", "libopenm_core.so")) {
                var entry = jar.getJarEntry("base/lib/arm64-v8a/" + lib);
                require(entry != null && entry.getSize() > 0, "Missing " + lib);
            }
            var seen = new HashSet<String>();
            X509Certificate cert = null;
            for (var entries = jar.entries(); entries.hasMoreElements();) {
                var entry = entries.nextElement();
                String name = entry.getName();
                require(seen.add(name), "Duplicate bundle entry");
                if (entry.isDirectory() || name.matches("(?i)META-INF/(MANIFEST\\.MF|[^/]+\\.(SF|RSA|DSA|EC))")) continue;
                require(!name.matches("[^/]+/lib/.*") || name.startsWith("base/lib/arm64-v8a/"), "Unexpected ABI");
                // JAR verification completes only once the entire entry has been read.
                try (var input = jar.getInputStream(entry)) { input.transferTo(OutputStream.nullOutputStream()); }
                var signers = entry.getCodeSigners();
                require(signers != null && signers.length == 1, "Unsigned or multiply signed entry: " + name);
                var signer = (X509Certificate) signers[0].getSignerCertPath().getCertificates().get(0);
                if (cert == null) cert = signer;
                require(cert.equals(signer), "Inconsistent signer");
            }
            require(cert != null, "Missing certificate");
            cert.checkValidity();
            require(!cert.getSubjectX500Principal().getName().contains("CN=Android Debug"), "Debug certificate");
            var digest = MessageDigest.getInstance("SHA-256").digest(cert.getEncoded());
            require(expected.equalsIgnoreCase(HexFormat.of().formatHex(digest)), "Unexpected signing certificate");
            System.out.println("Verified app.openm.openm " + args[1] + " ARM64 App Bundle");
        }
    }
}
