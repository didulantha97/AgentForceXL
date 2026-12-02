import { loadStyle } from "lightning/platformResourceLoader";
import FONTS from "@salesforce/resourceUrl/pmsPortalFonts";

let loading;

/**
 * Loads the packaged DM Sans / Manrope @font-face rules once per page. @font-face does not work
 * inside shadow DOM component CSS, so the stylesheet is injected globally. Never rejects: if the
 * resource cannot be loaded the font stacks fall back to system-ui / Georgia.
 * @param {LightningElement} component the calling root component
 * @returns {Promise<void>}
 */
export function loadPortalFonts(component) {
  if (!loading) {
    try {
      loading = Promise.resolve(
        loadStyle(component, FONTS + "/fonts.css")
      ).catch(() => {});
    } catch {
      loading = Promise.resolve();
    }
  }
  return loading;
}
