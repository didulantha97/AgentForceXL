/**
 * Who is the signed-in portal user? Shared by the portal controllers that scope everything to the customer's account
 * (User.Contact.AccountId). Never trust an account or contact id sent by the page.
 */
public inherited sharing class PMS_PortalContext {
  @TestVisible
  private static Id testAccountId;

  /** The account of the signed-in portal user; throws a plain-words error for users without one. */
  public static Id accountId() {
    if (Test.isRunningTest() && testAccountId != null) {
      return testAccountId;
    }
    User u = [
      SELECT ContactId, Contact.AccountId
      FROM User
      WHERE Id = :UserInfo.getUserId()
    ];
    if (u.ContactId == null || u.Contact.AccountId == null) {
      throw new PMS_Exception(
        'This page is for customers with a portal login.'
      );
    }
    return u.Contact.AccountId;
  }

  public static AuraHandledException handled(Exception e, String area) {
    String msg = e instanceof PMS_Exception
      ? e.getMessage()
      : 'Something went wrong. Please try again or contact us.';
    if (!(e instanceof PMS_Exception)) {
      System.debug(
        LoggingLevel.ERROR,
        'PMS ' + area + ': ' + e.getMessage() + '\n' + e.getStackTraceString()
      );
    }
    AuraHandledException ex = new AuraHandledException(msg);
    ex.setMessage(msg);
    return ex;
  }
}
