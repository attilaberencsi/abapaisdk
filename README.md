# ABAP AI SDK aka. ISLM Samples

## GitHub invoice PDF validation with ISLM

Demo: upload a GitHub invoice PDF in SAP GUI, let a vision capable LLM (via ISLM / ABAP GenAI SDK) read it,
check that all mandatory elements are on the invoice and get the values back as ABAP structures that you can
compare with master data later.

Package: `ZSAPDEV_ISLM_GENAI` · Transport: `A4HK900146` · ISLM scenario: `ZSAPDEV_GENAI_ABAP` (gemini-2.5-flash)

### Objects

| Object | Type | What it does |
| --- | --- | --- |
| `ZSAPDEV_ISLM_VALIDATE_PDF_STR` | Report | File browser, mode selection, shows the results in two ALVs |
| `ZIF_SAPDEV_ABAP_AI` | Interface | Public API and the result types (`ty_github_invoice`, `ty_validation_result`) |
| `ZCL_SAPDEV_ABAP_AI` | Class | Calls ISLM, parses the answer, runs the checks |
| `ZDEMO_ISLM_SIMPLE` | Class | The text-only ISLM sample the call pattern was taken from |

### How it works

```mermaid
sequenceDiagram
    actor Dev as User (SAP GUI)
    participant R as ZSAPDEV_ISLM_VALIDATE_PDF_STR
    participant C as ZCL_SAPDEV_ABAP_AI
    participant I as ISLM / AIC completion API
    participant L as LLM (gemini-2.5-flash)

    Dev->>R: F4 browse, pick PDF, choose mode, F8
    R->>R: gui_upload (BIN) -> xstring
    alt without response format
        R->>C: validate_github_invoice( pdf )
        Note over C: field names are listed in the system prompt
    else with response format
        R->>C: validate_github_invoice_str( pdf )
        Note over C: define_response_format()->json_schema()->from_string( schema )
    end
    C->>I: create_instance( scenario ), set_system_role
    C->>I: add_user_media_message()->add_media( document_pdf )->set_media_data( base64 )
    I->>L: PDF + prompt (+ JSON schema)
    L-->>I: JSON answer
    I-->>C: get_completion( ) as string
    C->>C: extract_json, /ui2/cl_json=>deserialize
    C->>C: check mandatory elements and amounts
    C-->>R: ty_validation_result
    R-->>Dev: ALV 1: validation result (F3) -> ALV 2: name/value pairs
```

#### Inside `validate`

```mermaid
flowchart TD
    A["PDF xstring"] --> B{"PDF empty?"}
    B -- yes --> M["add message, stop"]
    B -- no --> C["call_llm"]
    C -- "CX_AIC exception" --> M
    C --> D["extract_json: text between the outer braces"]
    D --> E["deserialize with /ui2/cl_json into ty_github_invoice"]
    E -- "parse error" --> M
    E --> F["check_mandatory_elements"]
    F --> G["check_consistency"]
    G --> H["build_fields: name/value pairs"]
    H --> I{"missing_fields and messages empty?"}
    I -- yes --> V["is_valid = X"]
    I -- no --> N["is_valid = space"]
```

### Two ways to tell the LLM what to return

| | `validate_github_invoice` | `validate_github_invoice_str` |
| --- | --- | --- |
| How the structure is passed | Key names in the system prompt | JSON schema as ISLM response format |
| Format guaranteed by the LLM | No, parsed best effort | Yes (schema is enforced) |
| Models | Anything that accepts PDFs, incl. Claude | Only models with `response_format` (see below) |
| Missing value on the PDF | Key can be omitted | Always returned as `''` or `0` |

#### Notes on the response format

Found by checking the ABAP GenAI SDK (package `SAIC_COMPLETION_API`), not from docs:

- API: `IF_AIC_COMPLETION_API~DEFINE_RESPONSE_FORMAT( )->JSON_SCHEMA( )->FROM_STRING( schema )`.
  The schema is a string that is syntax checked. There is no ABAP-type overload, `CL_AIC_RESPONSE_FORMAT=>FROM_TYPEDESCR`
  is commented out in the SDK.
- The answer still comes back as a string from `GET_COMPLETION( )`. `GET_RESPONSE_FORMAT_REFUSAL( )` tells you if
  the LLM refused the format.


### What is checked

Mandatory elements (missing ones end up in `missing_fields`):
supplier name and address, invoice number, invoice date, terms, due date, currency, bill-to name, address and VAT ID,
subtotal, tax, invoice total, balance due, and at least one line item with description, quantity, rate and amount.

Further findings (end up in `messages`, also make the invoice invalid):
supplier is not GitHub, line amounts do not add up to the subtotal, subtotal + tax is not the total,
total + applied transactions is not the balance due, due date before invoice date.

### Using it from your own code

```abap
DATA(lo_ai) = CAST zif_sapdev_abap_ai( NEW zcl_sapdev_abap_ai( ) ).
DATA(ls_result) = lo_ai->validate_github_invoice_str( lv_pdf_xstring ).

IF ls_result-is_valid = abap_true.
  " ls_result-invoice is ready to be compared with master data:
  "   supplier_name / bill_to_vat_id / currency / line_items / invoice_total ...
ELSE.
  " ls_result-missing_fields, ls_result-messages
  " ls_result-llm_response has the raw answer for debugging
ENDIF.
```

`ls_result-fields` holds the same data as name/value pairs (that is what the second ALV shows).


