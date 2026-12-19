/**
 * "My payments" list for the customer portal: the signed-in customer's payments, refunds and credits.
 *
 * Runs without sharing like the other portal controllers (external sharing is Private on PMS objects and
 * these records are not shared to portal users). Every row is scoped to the running user's own account
 * (PMS_PortalContext.accountId), never an id sent by the page. Read-only.
 *
 * Only customer-safe fields are selected: no payment intent / checkout session / gateway reference,
 * retry tokens or notes ever leave this class. Owner payouts, retainers, failed and expired attempts
 * are not shown.
 */
public without sharing class PMS_PortalPaymentsController {
  public class PaymentRow {
    @AuraEnabled
    public Id id;
    @AuraEnabled
    public Date paymentDate;
    /** Always positive; kind says which way the money moved. */
    @AuraEnabled
    public Decimal amount;
    @AuraEnabled
    public String currencyCode;
    @AuraEnabled
    public String method;
    /** Payment | Deposit | Refund | Credit */
    @AuraEnabled
    public String kind;
    /** Paid | Pending | Refunded | Refund Due | Credit */
    @AuraEnabled
    public String state;
    @AuraEnabled
    public String invoiceName;
  }

  private static final Set<String> SHOWN_TYPES = new Set<String>{
    'Payment',
    'Deposit',
    'Deposit Return',
    'Refund',
    'Refund Due',
    'Credit Allocation'
  };
  private static final Set<String> SHOWN_STATUS = new Set<String>{
    'Pending',
    'Succeeded',
    'Refunded'
  };

  @AuraEnabled(cacheable=false)
  public static List<PaymentRow> getMyPayments() {
    try {
      Id acct = PMS_PortalContext.accountId();
      List<PaymentRow> rows = new List<PaymentRow>();
      String cur = UserInfo.isMultiCurrencyOrganization()
        ? ', CurrencyIsoCode'
        : '';
      for (
        PMS_Payment__c p : (List<PMS_Payment__c>) Database.queryWithBinds(
          'SELECT Id, Amount__c, Received_Date__c, CreatedDate, Method__c, Payment_Type__c, Status__c, ' +
            'Invoice__r.Name, Invoice__r.Currency_Code__c' +
            cur +
            ' FROM PMS_Payment__c WHERE (Account__c = :acct OR Invoice__r.Account__c = :acct) ' +
            'AND Payment_Type__c IN :types AND Status__c IN :statuses ' +
            'ORDER BY Received_Date__c DESC NULLS LAST, CreatedDate DESC LIMIT 200',
          new Map<String, Object>{
            'acct' => acct,
            'types' => SHOWN_TYPES,
            'statuses' => SHOWN_STATUS
          },
          AccessLevel.SYSTEM_MODE
        )
      ) {
        rows.add(toRow(p));
      }
      return rows;
    } catch (Exception e) {
      throw PMS_PortalContext.handled(e, 'portal payments');
    }
  }

  @TestVisible
  static PaymentRow toRow(PMS_Payment__c p) {
    PaymentRow r = new PaymentRow();
    r.id = p.Id;
    r.paymentDate = p.Received_Date__c != null
      ? p.Received_Date__c
      : p.CreatedDate.date();
    r.amount = p.Amount__c == null ? 0 : Math.abs(p.Amount__c);
    r.method = p.Method__c;
    r.invoiceName = p.Invoice__r?.Name;
    String code = p.Invoice__r?.Currency_Code__c;
    if (String.isBlank(code) && UserInfo.isMultiCurrencyOrganization()) {
      code = (String) p.get('CurrencyIsoCode');
    }
    r.currencyCode = String.isBlank(code)
      ? UserInfo.getDefaultCurrency()
      : code;

    String t = p.Payment_Type__c;
    if (t == 'Refund Due') {
      r.kind = 'Refund';
      r.state = 'Refund Due';
    } else if (t == 'Refund' || t == 'Deposit Return') {
      r.kind = 'Refund';
      r.state = p.Status__c == 'Pending' ? 'Pending' : 'Refunded';
    } else if (t == 'Credit Allocation') {
      r.kind = 'Credit';
      r.state = 'Credit';
    } else {
      r.kind = t == 'Deposit' ? 'Deposit' : 'Payment';
      r.state = p.Status__c == 'Pending'
        ? 'Pending'
        : (p.Status__c == 'Refunded' ? 'Refunded' : 'Paid');
    }
    return r;
  }
}
