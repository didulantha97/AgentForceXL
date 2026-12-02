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
}
