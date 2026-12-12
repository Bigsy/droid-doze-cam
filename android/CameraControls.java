package com.hedworth.droiddozecam;

import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CaptureRequest;
import android.util.Range;
import android.util.Rational;

// Used only by the two modified scrcpy classes in camera-controls.jar.
public final class CameraControls {
    private CameraControls() {}

    private static boolean contains(int[] modes, int value) {
        if (modes != null) {
            for (int mode : modes) {
                if (mode == value) return true;
            }
        }
        return false;
    }

    private static float maxDiopters(CameraCharacteristics camera) {
        Float limit = camera.get(CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE);
        return limit != null && limit > 0
                && contains(camera.get(CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES), CaptureRequest.CONTROL_AF_MODE_OFF)
                && camera.getAvailableCaptureRequestKeys().contains(CaptureRequest.LENS_FOCUS_DISTANCE)
                ? limit : 0;
    }

    public static void describe(StringBuilder text, CameraCharacteristics camera) {
        try {
            Range<Integer> range = camera.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE);
            Rational step = camera.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP);
            if (range != null && step != null && step.floatValue() > 0 && range.getUpper() > range.getLower()) {
                text.append(", ev=").append(range.getLower()).append(':').append(range.getUpper()).append(':').append(step.floatValue());
            }
            text.append(", focus=").append(maxDiopters(camera));
            int[] modes = camera.get(CameraCharacteristics.CONTROL_AWB_AVAILABLE_MODES);
            text.append(", wb=");
            for (int i = 2; i <= 8; ++i) {
                if (contains(modes, i)) text.append(i);
            }
        } catch (RuntimeException ignored) {
            // Missing vendor metadata must not prevent listing cameras.
        }
    }

    public static void apply(CaptureRequest.Builder request, CameraCharacteristics camera) {
        // Recheck the actual lens at capture time. Saved choices may predate a firmware change.
        String ev = System.getenv("DDC_EV");
        String focus = System.getenv("DDC_FOCUS");
        String balance = System.getenv("DDC_WB");
        if (ev != null) {
            Range<Integer> range = camera.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE);
            int value = Integer.parseInt(ev);
            if (range != null && range.contains(value)) request.set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, value);
        }
        if (focus != null) {
            float distance = Float.parseFloat(focus);
            float limit = maxDiopters(camera);
            if (limit > 0 && distance >= 0 && distance <= limit) {
                request.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_OFF);
                request.set(CaptureRequest.LENS_FOCUS_DISTANCE, distance);
            }
        }
        if (balance != null) {
            int mode = Integer.parseInt(balance);
            if (mode >= 2 && mode <= 8 && contains(camera.get(CameraCharacteristics.CONTROL_AWB_AVAILABLE_MODES), mode)) {
                request.set(CaptureRequest.CONTROL_AWB_MODE, mode);
            }
        }
    }
}
