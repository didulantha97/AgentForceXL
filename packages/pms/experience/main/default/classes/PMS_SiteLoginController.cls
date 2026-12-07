/**
 * Custom sign in / forgot password / set password for the PMS Experience Cloud (LWR) sites, where the
 * standard login components are not available. Runs with sharing: it touches no records and only calls
 * the Site API. Responses are generic on purpose so they never reveal whether a user exists.
 */
public with sharing class PMS_SiteLoginController {
  @TestVisible
  private static final Integer MAX_USERNAME = 80;
  @TestVisible
  private static final Integer MAX_PASSWORD = 255;
  @TestVisible
  private static final Integer MAX_URL = 500;
  @TestVisible
  private static final Integer MIN_NEW_PASSWORD = 8;

  @TestVisible
  private static final Integer MAX_RESETS_PER_HOUR = 3;
  @TestVisible
  private static final Integer WINDOW_SECONDS = 3600;
  // Needs org cache capacity on the PMSSiteLogin partition (Setup > Platform Cache). Without it the
  // reset throttle is inactive (fails open) and Salesforce's own limits still apply.
  @TestVisible
  private static String cachePartition = 'local.PMSSiteLogin';
  @TestVisible
  private static Boolean guestOverride;
  @TestVisible
  private static Integer cacheWarnings = 0;

  public class Result {
    @AuraEnabled
    public Boolean success = false;
    @AuraEnabled
    public String url;
  }

  /** Signs the user in. On success returns the URL the browser must go to; otherwise success is false. */
  @AuraEnabled
  public static Result login(
    String username,
    String password,
    String startUrl
  ) {
    Result r = new Result();
    try {
      String user = clean(username);
      if (
        String.isBlank(user) ||
        user.length() > MAX_USERNAME ||
        String.isEmpty(password) ||
        password.length() > MAX_PASSWORD
      ) {
        return r;
      }
      PageReference ref = Site.login(user, password, safeStartUrl(startUrl));
      if (ref != null) {
        r.url = ref.getUrl();
        r.success = String.isNotBlank(r.url);
      }
    } catch (Exception e) {
      logType(e);
      r.success = false;
      r.url = null;
    }
    return r;
  }

  /**
   * Sends the reset email when the user exists. Always reports success so nothing is revealed. At most
   * MAX_RESETS_PER_HOUR requests per username per hour reach Salesforce (silently dropped beyond that).
   */
  @AuraEnabled
  public static Result forgotPassword(String username) {
    Result r = new Result();
    r.success = true;
    try {
      String user = clean(username);
      if (
        String.isNotBlank(user) &&
        user.length() <= MAX_USERNAME &&
        !throttled(user)
      ) {
        Site.forgotPassword(user);
      }
    } catch (Exception e) {
      // Same answer whether or not the user exists or the send failed.
      logType(e);
    }
    return r;
  }

  /**
   * Changes the signed-in user's password. Signed-out visitors are refused and the current password is
   * required. First login after an invitation or forced reset uses Salesforce's standard page.
   */
  @AuraEnabled
  public static Result setPassword(
    String newPassword,
    String verifyNewPassword,
    String oldPassword
  ) {
    Result r = new Result();
    try {
      if (isGuest()) {
        return r;
      }
      if (
        String.isEmpty(newPassword) ||
        newPassword.length() < MIN_NEW_PASSWORD ||
        newPassword.length() > MAX_PASSWORD ||
        newPassword != verifyNewPassword ||
        String.isBlank(oldPassword) ||
        oldPassword.length() > MAX_PASSWORD
      ) {
        return r;
      }
      PageReference ref = Site.changePassword(
        newPassword,
        verifyNewPassword,
        oldPassword
      );
      if (ref != null) {
        r.success = true;
        r.url = ref.getUrl();
      }
    } catch (Exception e) {
      logType(e);
      r.success = false;
      r.url = null;
    }
    return r;
  }

  private static Boolean isGuest() {
    return guestOverride != null
      ? guestOverride
      : Auth.CommunitiesUtil.isGuestUser();
  }

  private static void logType(Exception e) {
    System.debug(
      LoggingLevel.WARN,
      'PMS_SiteLoginController ' + e.getTypeName()
    );
  }

  /** Counts a reset request for the username; true once the hourly limit is used up. */
  @TestVisible
  private static Boolean throttled(String user) {
    try {
      Cache.OrgPartition part = Cache.Org.getPartition(cachePartition);
      String key =
        'r' +
        EncodingUtil.convertToHex(
          Crypto.generateDigest('SHA-256', Blob.valueOf(user.toLowerCase()))
        );
      Long now = System.currentTimeMillis();
      List<Long> state = nextWindow((List<Long>) part.get(key), now);
      Boolean limited = state[1] > MAX_RESETS_PER_HOUR;
      if (!limited) {
        Integer remaining = Math.max(
          300,
          (Integer) ((state[0] + WINDOW_SECONDS * 1000L - now) / 1000L)
        );
        part.put(key, state, remaining);
      }
      return limited;
    } catch (Exception e) {
      logType(e);
      warnCacheUnavailable();
      return false;
    }
  }

  /** Logs once per transaction that the throttle is inactive because the cache partition is unusable. */
  private static void warnCacheUnavailable() {
    if (cacheWarnings == 0) {
      System.debug(
        LoggingLevel.WARN,
        'PMS_SiteLoginController: the PMSSiteLogin platform cache partition is missing or has no capacity, so the password reset throttle is off. Assign org cache capacity to the PMSSiteLogin partition in Setup > Platform Cache.'
      );
    }
    cacheWarnings++;
  }

  /** Window logic behind the throttle: returns the new {windowStart, count}; a count above the max means limited. */
  @TestVisible
  private static List<Long> nextWindow(List<Long> state, Long now) {
    if (state == null || now - state[0] >= WINDOW_SECONDS * 1000L) {
      return new List<Long>{ now, 1L };
    }
    return new List<Long>{ state[0], state[1] + 1 };
  }

  private static String clean(String value) {
    return value == null ? null : value.trim();
  }

  /** Only a same-site relative path is accepted, so the start URL cannot become an open redirect. */
  @TestVisible
  private static String safeStartUrl(String url) {
    String u = clean(url);
    if (u != null) {
      String low = u.toLowerCase();
      if (low.contains('%5c') || low.contains('%2f%2f')) {
        return '/';
      }
      // Check the raw value: trim() would silently drop leading/trailing control characters.
      for (Integer i = 0; i < url.length(); i++) {
        if (url.charAt(i) < 32) {
          return '/';
        }
      }
    }
    if (
      String.isBlank(u) ||
      u.length() > MAX_URL ||
      !u.startsWith('/') ||
      u.startsWith('//') ||
      u.contains('\\') ||
      u.contains(':') ||
      u.contains('\n') ||
      u.contains('\r')
    ) {
      return '/';
    }
    return u;
  }
}
