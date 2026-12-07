/** Site.login / forgotPassword / changePassword cannot succeed in tests: assert graceful, generic results. */
@isTest
private class PMS_SiteLoginControllerTest {
  @isTest
  static void loginRejectsBadInput() {
    System.assertEquals(
      false,
      PMS_SiteLoginController.login(null, 'x', '/').success
    );
    System.assertEquals(
      false,
      PMS_SiteLoginController.login('  ', 'x', '/').success
    );
    System.assertEquals(
      false,
      PMS_SiteLoginController.login('a@b.test', '', '/').success
    );
    System.assertEquals(
      false,
      PMS_SiteLoginController.login('a'.repeat(81), 'x', '/').success
    );
    System.assertEquals(
      false,
      PMS_SiteLoginController.login('a@b.test', 'p'.repeat(256), '/').success
    );
  }

  @isTest
  static void loginIsGenericWhenSiteLoginFails() {
    PMS_SiteLoginController.Result r = PMS_SiteLoginController.login(
      'nobody@example.test',
      'wrong-password',
      '/bookings'
    );
    System.assertEquals(false, r.success);
    System.assertEquals(null, r.url);
  }

  @isTest
  static void forgotPasswordAlwaysSucceeds() {
    System.assertEquals(
      true,
      PMS_SiteLoginController.forgotPassword('nobody@example.test').success
    );
    System.assertEquals(
      true,
      PMS_SiteLoginController.forgotPassword(null).success
    );
    System.assertEquals(
      true,
      PMS_SiteLoginController.forgotPassword('a'.repeat(200)).success
    );
  }

  @isTest
  static void setPasswordValidatesAndHandlesFailure() {
    System.assertEquals(
      false,
      PMS_SiteLoginController.setPassword(null, null, null).success
    );
    System.assertEquals(
      false,
      PMS_SiteLoginController.setPassword('short', 'short', null).success
    );
    System.assertEquals(
      false,
      PMS_SiteLoginController.setPassword('Longenough1', 'Different1', null)
        .success
    );
    System.assertEquals(
      false,
      PMS_SiteLoginController.setPassword(
          'Longenough1',
          'Longenough1',
          'o'.repeat(256)
        )
        .success
    );
    // blank old password is refused server side
    System.assertEquals(
      false,
      PMS_SiteLoginController.setPassword('Longenough1', 'Longenough1', '')
        .success
    );
    System.assertEquals(
      false,
      PMS_SiteLoginController.setPassword('Longenough1', 'Longenough1', '  ')
        .success
    );
    // valid input: Site.changePassword returns null / throws in tests, which must read as failure
    PMS_SiteLoginController.Result r = PMS_SiteLoginController.setPassword(
      'Longenough1',
      'Longenough1',
      'OldPassw0rd'
    );
    System.assertEquals(false, r.success);
    System.assertEquals(null, r.url);
  }

  @isTest
  static void setPasswordRefusesGuests() {
    PMS_SiteLoginController.guestOverride = true;
    System.assertEquals(
      false,
      PMS_SiteLoginController.setPassword(
          'Longenough1',
          'Longenough1',
          'OldPassw0rd'
        )
        .success
    );
  }

  @isTest
  static void throttleFailsOpenWhenPartitionUnusable() {
    // Point at a partition that does not exist so the cache call fails in any org; the throttle must fail open.
    PMS_SiteLoginController.cachePartition = 'local.PMSNoSuchPartition';
    Test.startTest();
    Boolean first = PMS_SiteLoginController.throttled('nobody@example.com');
    Boolean second = PMS_SiteLoginController.throttled('nobody@example.com');
    Test.stopTest();
    System.assertEquals(false, first);
    System.assertEquals(false, second);
    System.assertEquals(2, PMS_SiteLoginController.cacheWarnings);
  }

  @isTest
  static void throttleWindowCountsAndResets() {
    Long now = 1000000L;
    List<Long> s = PMS_SiteLoginController.nextWindow(null, now);
    System.assertEquals(1L, s[1]);
    s = PMS_SiteLoginController.nextWindow(s, now + 1000);
    s = PMS_SiteLoginController.nextWindow(s, now + 2000);
    System.assertEquals(3L, s[1]);
    s = PMS_SiteLoginController.nextWindow(s, now + 3000);
    System.assert(s[1] > PMS_SiteLoginController.MAX_RESETS_PER_HOUR);
    // a new window starts after the hour
    s = PMS_SiteLoginController.nextWindow(s, now + 3600000L + 1);
    System.assertEquals(1L, s[1]);
  }

  @isTest
  static void forgotPasswordStaysGenericWithoutCachePartition() {
    for (Integer i = 0; i < 5; i++) {
      System.assertEquals(
        true,
        PMS_SiteLoginController.forgotPassword('User@Example.test').success
      );
    }
  }

  @isTest
  static void startUrlOnlyAllowsRelativePaths() {
    System.assertEquals(
      '/bookings?x=1',
      PMS_SiteLoginController.safeStartUrl(' /bookings?x=1 ')
    );
    System.assertEquals('/', PMS_SiteLoginController.safeStartUrl(null));
    System.assertEquals(
      '/',
      PMS_SiteLoginController.safeStartUrl('//evil.test')
    );
    System.assertEquals(
      '/',
      PMS_SiteLoginController.safeStartUrl('https://evil.test')
    );
    System.assertEquals(
      '/',
      PMS_SiteLoginController.safeStartUrl('/\\evil.test')
    );
    System.assertEquals('/', PMS_SiteLoginController.safeStartUrl('relative'));
    System.assertEquals(
      '/',
      PMS_SiteLoginController.safeStartUrl('/a/' + 'b'.repeat(500))
    );
    System.assertEquals('/', PMS_SiteLoginController.safeStartUrl('/a\nb'));
    System.assertEquals(
      '/',
      PMS_SiteLoginController.safeStartUrl(
        '/a' + String.fromCharArray(new List<Integer>{ 1 })
      )
    );
    System.assertEquals(
      '/',
      PMS_SiteLoginController.safeStartUrl('/%5Cevil.test')
    );
    System.assertEquals(
      '/',
      PMS_SiteLoginController.safeStartUrl('/%2f%2Fevil.test')
    );
  }

  @isTest
  static void startUrlRejectsKnownRedirectTricks() {
    List<String> bad = new List<String>{
      '//evil.com',
      '/\\evil.com',
      '/%5cevil.com',
      '/%5Cevil.com',
      'javascript:alert(1)',
      '/a' + String.fromCharArray(new List<Integer>{ 7 }),
      String.fromCharArray(new List<Integer>{ 9 }) + '/ok'
    };
    for (String u : bad) {
      System.assertEquals(
        '/',
        PMS_SiteLoginController.safeStartUrl(u),
        'Should reject: ' + u
      );
    }
    System.assertEquals('/path', PMS_SiteLoginController.safeStartUrl('/path'));
    System.assertEquals(
      '/a/b?c=1',
      PMS_SiteLoginController.safeStartUrl('/a/b?c=1')
    );
  }

  @isTest
  static void setPasswordGuestRefusedEvenWithValidInput() {
    PMS_SiteLoginController.guestOverride = true;
    PMS_SiteLoginController.Result r = PMS_SiteLoginController.setPassword(
      'Longenough1',
      'Longenough1',
      'OldPassw0rd'
    );
    System.assertEquals(false, r.success);
    System.assertEquals(null, r.url);
  }

  @isTest
  static void setPasswordLengthAndMismatchRefused() {
    PMS_SiteLoginController.guestOverride = false;
    // 7 characters is below the minimum, 8 passes validation (then fails generically in tests)
    System.assertEquals(
      false,
      PMS_SiteLoginController.setPassword('1234567', '1234567', 'Old1').success
    );
    System.assertEquals(
      false,
      PMS_SiteLoginController.setPassword(
          'p'.repeat(256),
          'p'.repeat(256),
          'Old1'
        )
        .success
    );
    System.assertEquals(
      false,
      PMS_SiteLoginController.setPassword('Longenough1', 'Longenough2', 'Old1')
        .success
    );
    System.assertEquals(
      false,
      PMS_SiteLoginController.setPassword('Longenough1', null, 'Old1').success
    );
  }

  // ------------------------------------------------------------------ extra branch coverage

  @isTest
  static void loginAcceptsLimitsAndStaysGeneric() {
    // exactly at the limits the input is passed on to Site.login, which cannot succeed in a test
    PMS_SiteLoginController.Result atLimit = PMS_SiteLoginController.login(
      ' ' + 'a'.repeat(PMS_SiteLoginController.MAX_USERNAME) + ' ',
      'p'.repeat(PMS_SiteLoginController.MAX_PASSWORD),
      '/bookings'
    );
    System.assertEquals(false, atLimit.success);
    System.assertEquals(null, atLimit.url);
    // a hostile start URL never makes a failed login look successful
    PMS_SiteLoginController.Result hostile = PMS_SiteLoginController.login(
      'nobody@example.test',
      'wrong-password',
      'https://evil.test/'
    );
    System.assertEquals(false, hostile.success);
    System.assertEquals(null, hostile.url);
    System.assertEquals(
      false,
      PMS_SiteLoginController.login('nobody@example.test', null, null).success
    );
  }

  @isTest
  static void forgotPasswordHandlesLengthsAndThrottleErrors() {
    System.assertEquals(
      true,
      PMS_SiteLoginController.forgotPassword(
          'a'.repeat(PMS_SiteLoginController.MAX_USERNAME)
        )
        .success
    );
    System.assertEquals(
      true,
      PMS_SiteLoginController.forgotPassword(
          'a'.repeat(PMS_SiteLoginController.MAX_USERNAME + 1)
        )
        .success
    );
    System.assertEquals(
      true,
      PMS_SiteLoginController.forgotPassword('   ').success
    );
    // a null partition name makes the cache call throw: the request still gets the generic answer
    PMS_SiteLoginController.cachePartition = null;
    Integer before = PMS_SiteLoginController.cacheWarnings;
    System.assertEquals(
      true,
      PMS_SiteLoginController.forgotPassword('nobody@example.test').success
    );
    System.assertEquals(before + 1, PMS_SiteLoginController.cacheWarnings);
    PMS_SiteLoginController.cachePartition = 'local.PMSSiteLogin';
    // whatever the partition state in this org, the throttle never throws
    PMS_SiteLoginController.throttled('someone@example.test');
  }

  @isTest
  static void throttleWindowBoundaries() {
    Long now = 5000000L;
    List<Long> first = PMS_SiteLoginController.nextWindow(null, now);
    // one millisecond before the hour is over still counts in the same window
    List<Long> inside = PMS_SiteLoginController.nextWindow(
      first,
      now + PMS_SiteLoginController.WINDOW_SECONDS * 1000L - 1
    );
    System.assertEquals(now, inside[0]);
    System.assertEquals(2L, inside[1]);
    // exactly one hour later a new window starts
    List<Long> after = PMS_SiteLoginController.nextWindow(
      first,
      now + PMS_SiteLoginController.WINDOW_SECONDS * 1000L
    );
    System.assertEquals(
      now + PMS_SiteLoginController.WINDOW_SECONDS * 1000L,
      after[0]
    );
    System.assertEquals(1L, after[1]);
    // the limit itself is allowed, the next request is limited
    List<Long> s = first;
    for (Integer i = 1; i < PMS_SiteLoginController.MAX_RESETS_PER_HOUR; i++) {
      s = PMS_SiteLoginController.nextWindow(s, now + i);
    }
    System.assertEquals(
      (Long) PMS_SiteLoginController.MAX_RESETS_PER_HOUR,
      s[1]
    );
    s = PMS_SiteLoginController.nextWindow(s, now + 100);
    System.assert(s[1] > PMS_SiteLoginController.MAX_RESETS_PER_HOUR);
  }

  @isTest
  static void setPasswordBoundaries() {
    PMS_SiteLoginController.guestOverride = false;
    String atMin = 'p'.repeat(PMS_SiteLoginController.MIN_NEW_PASSWORD);
    String atMax = 'p'.repeat(PMS_SiteLoginController.MAX_PASSWORD);
    // valid at both ends: Site.changePassword returns null in tests, which reads as failure
    PMS_SiteLoginController.Result lo = PMS_SiteLoginController.setPassword(
      atMin,
      atMin,
      'OldPassw0rd'
    );
    System.assertEquals(false, lo.success);
    System.assertEquals(null, lo.url);
    PMS_SiteLoginController.Result hi = PMS_SiteLoginController.setPassword(
      atMax,
      atMax,
      'o'.repeat(PMS_SiteLoginController.MAX_PASSWORD)
    );
    System.assertEquals(false, hi.success);
    System.assertEquals(null, hi.url);
    // one over the maximum is refused before Site is called
    String tooLong = atMax + 'p';
    System.assertEquals(
      false,
      PMS_SiteLoginController.setPassword(tooLong, tooLong, 'Old1').success
    );
    System.assertEquals(
      false,
      PMS_SiteLoginController.setPassword('', '', 'Old1').success
    );
  }

  @isTest
  static void startUrlEdgeCases() {
    String atMax = '/' + 'a'.repeat(PMS_SiteLoginController.MAX_URL - 1);
    System.assertEquals(atMax, PMS_SiteLoginController.safeStartUrl(atMax));
    System.assertEquals('/', PMS_SiteLoginController.safeStartUrl(atMax + 'a'));
    System.assertEquals('/', PMS_SiteLoginController.safeStartUrl(''));
    System.assertEquals('/', PMS_SiteLoginController.safeStartUrl('   '));
    System.assertEquals('/', PMS_SiteLoginController.safeStartUrl('/a:b'));
    System.assertEquals('/', PMS_SiteLoginController.safeStartUrl('/a\\b'));
    System.assertEquals('/', PMS_SiteLoginController.safeStartUrl('/a\rb'));
    System.assertEquals('/', PMS_SiteLoginController.safeStartUrl('/a%5Cb'));
    System.assertEquals('/', PMS_SiteLoginController.safeStartUrl('/%2F%2f'));
    System.assertEquals(
      '/',
      PMS_SiteLoginController.safeStartUrl(
        '/' + String.fromCharArray(new List<Integer>{ 0 })
      )
    );
    System.assertEquals('/', PMS_SiteLoginController.safeStartUrl('/'));
    System.assertEquals(
      '/s/page?a=1&b=2#x',
      PMS_SiteLoginController.safeStartUrl('/s/page?a=1&b=2#x')
    );
    // a single slash-encoded character is fine, only doubled %2f is refused
    System.assertEquals(
      '/a%2Fb',
      PMS_SiteLoginController.safeStartUrl('/a%2Fb')
    );
  }
}
