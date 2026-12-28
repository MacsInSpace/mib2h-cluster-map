package de.audi.atip.interapp.combi.bap.navi;

import de.audi.atip.interapp.combi.bap.navi.data.CombiBAPNaviDestination;

/*
 * Compile-time stand-in, never packed: every method any checked firmware has.
 * mapViewChanged and updateLockingState are missing on some; the cockpit
 * module there never calls them.
 */
public interface CombiBAPServiceNaviListener {
    void startRouteGuidanceToHomeAddress();
    void startRouteGuidance(CombiBAPNaviDestination d);
    void stopRouteGuidance();
    void repeatLastNavAnnouncement();
    void setVoiceGuidanceState(int a);
    void setActiveRGType(int a);
    void setMapColor(int a);
    void setMapType(int a, int b);
    void setMapView(int a, int b);
    void mapViewChanged(boolean a);
    void setMapVisibility(boolean a, boolean b);
    void setMapOrientation(int a);
    void setMapScale(int a);
    void setMapScaleSetting(int a);
    void startPOISearch(int a, int b);
    void setMapPresentation(boolean a, boolean b, boolean c);
    void resetSupportedMapViews();
    void updateLockingState(boolean a);
}
