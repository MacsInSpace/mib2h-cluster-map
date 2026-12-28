#!/bin/bash
# ClusterMapBapZoom.jar against stand-ins of the car's service registry and
# the navigation's cockpit listener:
#  1. It registers once, after the navigation's own listener is there.
#  2. Every call goes on to that listener, steps included.
#  3. With no CarPlay on the cockpit no step leaves the HMI.
#   tests/bapzoom_logic_test.sh [ClusterMapBapZoom.jar]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
JAR=${1:-"$ROOT/build/ClusterMapBapZoom.jar"}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/s/de/esolutions/hmi/widgets/audi/base" "$T/s/de/audi/atip/base" "$T/s/org/osgi/framework" "$T/c"
echo 'package org.osgi.framework; public interface ServiceReference {}' > "$T/s/org/osgi/framework/ServiceReference.java"
cat > "$T/s/org/osgi/framework/BundleContext.java" <<'J'
package org.osgi.framework;
public interface BundleContext {
    ServiceReference getServiceReference(String n);
    Object getService(ServiceReference r);
    Object registerService(String n, Object o, java.util.Dictionary d);
}
J
echo 'package de.audi.atip.base; public interface IFrameworkAccess { org.osgi.framework.BundleContext getBundleCxt(); }' > "$T/s/de/audi/atip/base/IFrameworkAccess.java"
echo 'package de.esolutions.hmi.widgets.audi.base; public class AbstractWidget { public static de.audi.atip.base.IFrameworkAccess framework; }' > "$T/s/de/esolutions/hmi/widgets/audi/base/AbstractWidget.java"
cat > "$T/s/Run.java" <<'J'
import java.lang.reflect.*;
import java.util.*;
import org.osgi.framework.*;
import de.audi.atip.interapp.combi.bap.navi.CombiBAPServiceNaviListener;

public class Run {
    static class Ref implements ServiceReference { Object o; Ref(Object o) { this.o = o; } }
    static final Map<String, Object> have = new HashMap<>();
    static final List<Object> registered = new ArrayList<>();
    static final List<String> calls = new ArrayList<>();

    public static void main(String[] a) throws Exception {
        final String N = "de.audi.atip.interapp.combi.bap.navi.CombiBAPServiceNavi";
        final BundleContext bc = new BundleContext() {
            public ServiceReference getServiceReference(String n) { Object o = have.get(n); return o == null ? null : new Ref(o); }
            public Object getService(ServiceReference r) { return ((Ref) r).o; }
            public Object registerService(String n, Object o, Dictionary d) {
                if (!n.equals(N + "Listener")) throw new IllegalStateException(n);
                registered.add(o); return null;
            }
        };
        de.esolutions.hmi.widgets.audi.base.AbstractWidget.framework = new de.audi.atip.base.IFrameworkAccess() {
            public BundleContext getBundleCxt() { return bc; }
        };
        Class.forName("local.clustermap.BapZoom").getMethod("start").invoke(null);
        Class.forName("local.clustermap.BapZoom").getMethod("start").invoke(null);
        have.put(N, new Object());                      // the cockpit side alone: not yet
        Thread.sleep(3500);
        check(registered.isEmpty(), "waits for the navigation's listener");
        Object stock = Proxy.newProxyInstance(Run.class.getClassLoader(), new Class[] {CombiBAPServiceNaviListener.class},
            (p, m, args) -> { calls.add(m.getName() + Arrays.toString(args)); return null; });
        have.put(N + "Listener", stock);
        for (int i = 0; i < 80 && registered.isEmpty(); i++) Thread.sleep(100);
        Thread.sleep(300);
        check(registered.size() == 1, "registered once");
        Object ours = registered.get(0);
        int n = 0;
        for (Method m : CombiBAPServiceNaviListener.class.getMethods()) {
            Object[] args = new Object[m.getParameterTypes().length];
            for (int i = 0; i < args.length; i++) {
                Class<?> t = m.getParameterTypes()[i];
                args[i] = t == int.class ? (Object) (n * 10 + i - 5) : t == boolean.class ? (Object) (i % 2 == 0) : null;
            }
            calls.clear();
            m.invoke(ours, args);
            String want = m.getName() + (args.length == 0 ? "null" : Arrays.toString(args));
            check(calls.size() == 1 && calls.get(0).equals(want), "passed on: " + want);
            n++;
        }
        System.out.println("bapzoom_logic_test: ok, " + n + " calls passed on");
        System.exit(0);
    }
    static void check(boolean ok, String what) {
        if (!ok) { System.out.println("FAIL  " + what + " " + calls); System.exit(1); }
    }
}
J
javac --release 8 -nowarn -d "$T/c" $(find "$T/s" "$ROOT/java/bapzoom/stubs" -name '*.java') 2>&1 | grep -v -i '^note\|warning' || true
java -Xverify:all -cp "$T/c:$JAR" Run
