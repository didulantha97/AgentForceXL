@isTest
private class PMS_PortalContextTest {
  @isTest
  static void testOverrideWinsInTests() {
    Account a = PMS_ExperienceTestFactory.account('Override Co');
    PMS_PortalContext.testAccountId = a.Id;
    Assert.areEqual(a.Id, PMS_PortalContext.accountId());
  }

  @isTest
  static void staffUserWithoutContactIsRefused() {
    PMS_PortalContext.testAccountId = null;
    try {
      PMS_PortalContext.accountId();
      Assert.fail('a user with no contact is not a portal customer');
    } catch (PMS_Exception e) {
      Assert.areEqual(
        'This page is for customers with a portal login.',
        e.getMessage()
      );
    }
  }

  @isTest
  static void handledKeepsPlainMessagesAndHidesInternalOnes() {
    AuraHandledException plain = PMS_PortalContext.handled(
      new PMS_Exception('Booking not found.'),
      'test'
    );
    Assert.areEqual('Booking not found.', plain.getMessage());
    AuraHandledException hidden = PMS_PortalContext.handled(
      new DmlException('FIELD_CUSTOM_VALIDATION_EXCEPTION internal detail'),
      'test'
    );
    Assert.areEqual(
      'Something went wrong. Please try again or contact us.',
      hidden.getMessage()
    );
  }
}
