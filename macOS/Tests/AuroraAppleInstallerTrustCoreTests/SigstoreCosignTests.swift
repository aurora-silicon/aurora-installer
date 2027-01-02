#if os(macOS)
  import Foundation

  import XCTest

  @testable import AuroraBootc

  final class SigstoreCosignTests: XCTestCase {
    private static let keylessBundleBase64 =
      "eyJtZWRpYVR5cGUiOiJhcHBsaWNhdGlvbi92bmQuZGV2LnNpZ3N0b3JlLmJ1bmRsZS52MC4zK2pzb24iLCAidmVyaWZpY2F0aW9u"
      + "TWF0ZXJpYWwiOnsiY2VydGlmaWNhdGUiOnsicmF3Qnl0ZXMiOiJNSUlHMlRDQ0JsK2dBd0lCQWdJVVNpMWFkSkdpQ2RvUEZHcDhE"
      + "VWxYYjBQR1dqNHdDZ1lJS29aSXpqMEVBd013TnpFVk1CTUdBMVVFQ2hNTWMybG5jM1J2Y21VdVpHVjJNUjR3SEFZRFZRUURFeFZ6"
      + "YVdkemRHOXlaUzFwYm5SbGNtMWxaR2xoZEdVd0hoY05Nall4TWpJeU1UWXdNak0wV2hjTk1qWXhNakl5TVRZeE1qTTBXakFBTUZr"
      + "d0V3WUhLb1pJemowQ0FRWUlLb1pJemowREFRY0RRZ0FFakJ1TEZSandLSENoSlZYUVVza1ZRdTNFMWdnYUFQWCtYaEwzVWpGYXd5"
      + "U1RVa1dEd0tpcVVIODRzMUJxSGhNTnNWeU5PV3B0NHd1ZDFQMGxIdERMamFPQ0JYNHdnZ1Y2TUE0R0ExVWREd0VCL3dRRUF3SUhn"
      + "REFUQmdOVkhTVUVEREFLQmdnckJnRUZCUWNEQXpBZkJnTlZIU01FR0RBV2dCVGYwK25QVmlRUmx2bW8yT2tvVmFMR0xoaGtQekJx"
      + "QmdOVkhSRUJBZjhFWURCZWhseG9kSFJ3Y3pvdkwyZHBkR2gxWWk1amIyMHZkSFZ1WVMxdmN5OTBkVzVoVDFNdkxtZHBkR2gxWWk5"
      + "M2IzSnJabXh2ZDNNdmNtVjFjMkZpYkdVdFluVnBiR1F0YVcxaFoyVXVlVzFzUUhKbFpuTXZhR1ZoWkhNdmJXRnBiakE1QmdvckJn"
      + "RUVBWU8vTUFFQkJDdG9kSFJ3Y3pvdkwzUnZhMlZ1TG1GamRHbHZibk11WjJsMGFIVmlkWE5sY21OdmJuUmxiblF1WTI5dE1CWUdD"
      + "aXNHQVFRQmc3OHdBUUlFQ0hOamFHVmtkV3hsTURZR0Npc0dBUVFCZzc4d0FRTUVLRE00TkdFMk9XTTBaV00zWWpjMU9ETXpNVGhp"
      + "T1RVNVltUTRNVEl6WW1ZMk56QTJOREkwWVdRd0dnWUtLd1lCQkFHRHZ6QUJCQVFNUW5WcGJHUWdRbTl1YVhSdk1Cd0dDaXNHQVFR"
      + "Qmc3OHdBUVVFRG5SMWJtRXRiM012ZEhWdVlVOVRNQjBHQ2lzR0FRUUJnNzh3QVFZRUQzSmxabk12YUdWaFpITXZiV0ZwYmpBN0Jn"
      + "b3JCZ0VFQVlPL01BRUlCQzBNSzJoMGRIQnpPaTh2ZEc5clpXNHVZV04wYVc5dWN5NW5hWFJvZFdKMWMyVnlZMjl1ZEdWdWRDNWpi"
      + "MjB3YkFZS0t3WUJCQUdEdnpBQkNRUmVERnhvZEhSd2N6b3ZMMmRwZEdoMVlpNWpiMjB2ZEhWdVlTMXZjeTkwZFc1aFQxTXZMbWRw"
      + "ZEdoMVlpOTNiM0pyWm14dmQzTXZjbVYxYzJGaWJHVXRZblZwYkdRdGFXMWhaMlV1ZVcxc1FISmxabk12YUdWaFpITXZiV0ZwYmpB"
      + "NEJnb3JCZ0VFQVlPL01BRUtCQ29NS0RNNE5HRTJPV00wWldNM1lqYzFPRE16TVRoaU9UVTVZbVE0TVRJelltWTJOekEyTkRJMFlX"
      + "UXdIUVlLS3dZQkJBR0R2ekFCQ3dRUERBMW5hWFJvZFdJdGFHOXpkR1ZrTURFR0Npc0dBUVFCZzc4d0FRd0VJd3doYUhSMGNITTZM"
      + "eTluYVhSb2RXSXVZMjl0TDNSMWJtRXRiM012ZEhWdVlVOVRNRGdHQ2lzR0FRUUJnNzh3QVEwRUtnd29NemcwWVRZNVl6UmxZemRp"
      + "TnpVNE16TXhPR0k1TlRsaVpEZ3hNak5pWmpZM01EWTBNalJoWkRBZkJnb3JCZ0VFQVlPL01BRU9CQkVNRDNKbFpuTXZhR1ZoWkhN"
      + "dmJXRnBiakFhQmdvckJnRUVBWU8vTUFFUEJBd01DakV3TWpreU5UQXdNVE13S2dZS0t3WUJCQUdEdnpBQkVBUWNEQnBvZEhSd2N6"
      + "b3ZMMmRwZEdoMVlpNWpiMjB2ZEhWdVlTMXZjekFaQmdvckJnRUVBWU8vTUFFUkJBc01DVEl5TXpjek16azJOREJrQmdvckJnRUVB"
      + "WU8vTUFFU0JGWU1WR2gwZEhCek9pOHZaMmwwYUhWaUxtTnZiUzkwZFc1aExXOXpMM1IxYm1GUFV5OHVaMmwwYUhWaUwzZHZjbXRt"
      + "Ykc5M2N5OWlkV2xzWkMxaWIyNXBkRzh1ZVcxc1FISmxabk12YUdWaFpITXZiV0ZwYmpBNEJnb3JCZ0VFQVlPL01BRVRCQ29NS0RN"
      + "NE5HRTJPV00wWldNM1lqYzFPRE16TVRoaU9UVTVZbVE0TVRJelltWTJOekEyTkRJMFlXUXdHQVlLS3dZQkJBR0R2ekFCRkFRS0RB"
      + "aHpZMmhsWkhWc1pUQlZCZ29yQmdFRUFZTy9NQUVWQkVjTVJXaDBkSEJ6T2k4dloybDBhSFZpTG1OdmJTOTBkVzVoTFc5ekwzUjFi"
      + "bUZQVXk5aFkzUnBiMjV6TDNKMWJuTXZOVEV3TXpJeU1ERTNOamd2WVhSMFpXMXdkSE12TVRBV0Jnb3JCZ0VFQVlPL01BRVdCQWdN"
      + "Qm5CMVlteHBZekEzQmdvckJnRUVBWU8vTUFFWUJDa01KM0psY0c4NmRIVnVZUzF2Y3k5MGRXNWhUMU02Y21WbU9uSmxabk12YUdW"
      + "aFpITXZiV0ZwYmpDQmlnWUtLd1lCQkFIV2VRSUVBZ1I4QkhvQWVBQjJBTjA5TUdyR3h4RXlZeGtlSEpsbk53S2lTbDY0M2p5dC80"
      + "ZUtjb0F2S2U2T0FBQUJvcDU5ZnM0QUFBUURBRWN3UlFJaEFOMmxiSTM4OWkzSlJRQnEwSVU1OUFUam5oZTRhWVJCd0hXT0EwYnhS"
      + "VWJ6QWlBQjJaU0c0RkhnbFNHTlFJYWpPaVpRdlV3TmdHbDFrNVVJVStadHhCbndlakFLQmdncWhrak9QUVFEQXdOb0FEQmxBakJY"
      + "Nm9mVFJvVTNhTFlyOUx5RzdhcTRJYVNFeXBjL0lyQ2dHdlVPOGFpdXJ0UTB1b0F1QlNMMHArcUtlSWxYWk1vQ01RRFVlYkZJVlla"
      + "d0hjQmtUeE1KRnhhMmFHZzhIbjcvUWVDazU5aDY1aW0va0IvNUdBUUlDdHRNU1IzaWtCYlQ2dlU9In0sICJ0bG9nRW50cmllcyI6"
      + "W3sibG9nSW5kZXgiOiI0NTQ4OTIxMDI0IiwgImxvZ0lkIjp7ImtleUlkIjoid05JOWF0UUdseitWV2ZPNkxSeWdINFFVZlkvOFc0"
      + "UkZ3aVQ1aTVXUmdCMD0ifSwgImtpbmRWZXJzaW9uIjp7ImtpbmQiOiJkc3NlIiwgInZlcnNpb24iOiIwLjAuMSJ9LCAiaW50ZWdy"
      + "YXRlZFRpbWUiOiIxNzk3OTU1MzU0IiwgImluY2x1c2lvblByb21pc2UiOnsic2lnbmVkRW50cnlUaW1lc3RhbXAiOiJNRVFDSUR3"
      + "TTVnTzFKMnJEdFVlZThVN1lhVXBWc1RMTTB2b0hwMDVXRkZtQkFXZzZBaUI3V3RCaWxIOU5zZkRBNGRBVTZZYWdkS1pvQjJ5SXZu"
      + "WnpYTk9LKzNJTld3PT0ifSwgImluY2x1c2lvblByb29mIjp7ImxvZ0luZGV4IjoiMjAxODU2MjM4IiwgInJvb3RIYXNoIjoiYzBO"
      + "STFjZWd1NVY0SXBsM1I1NGtnZ1pEbExPV3Z1SGkxejV1NGhEUXRTOD0iLCAidHJlZVNpemUiOiIyMDE4NTYyNDMiLCAiaGFzaGVz"
      + "IjpbImR4bVphRG5peGhqc0l6Q3lrU3BYZGdHcEhja3J5T0p3SnR1dm9nUUMyQTQ9IiwgInNwUmZkVFF6cmxjWWdNSHNxQlR2Umoy"
      + "N2Z2MFd4WHQ2WGZmZFZ2cDJRdEE9IiwgIkJZNC9oK3R0Ump4LzZIaWtCVUlJNUFqa3R3aFgrczNTdVV1ZUtEUVZDaDg9IiwgIjBE"
      + "QXlRTXNQZFRzOXQ2Y0k5S2JUQk9USUFhem9CVEk4RHlhOE9WS3VXaUE9IiwgInZLdmdwR0tNRmhFcC9vdXp6UnZVUkNpR2VFSmVa"
      + "ZTJJWitpd3ZERWN4T2M9IiwgIndhcHRueG5XZ0FjeFFzMXlwYWJCZzJPUzJiU3Irb3l4RWs0a1ZTbnpMU1U9IiwgIlgzakRXOUIv"
      + "OUJwbzUzdHhoUC9XT1VZQUhiQ1g2cXgwekJqbjhuY3VoZFE9IiwgIjZDQlBlaThlN0VUVGVSVit3TE9yYlFUSE9aQzJwQUNZYjhJ"
      + "dERidnpoZ2s9IiwgIm5QWGVLODRiVmQ1SE9VbFBjclI1ekQ3MXFaaFNRU0pjaTJneGdjL3ppNEU9IiwgIkxadE52N2Qzd2FROW1S"
      + "OFZUUUVEZndUa0hKK2tNY3RkeFBsK05SQTN3Y009IiwgIkdWMGt3bzZMbnFza1g3azZDTkw5R005aHpSanlwWWd2WGRMRmJVczlZ"
      + "a289IiwgIlJ2b3RLakYwcmtLQlc1aEdyZXhlQlNtWGVidUJnWmNlZlIvbkd0ZWJLU289IiwgIlpLSHBoTWNKNnBWTGFrNjNKSEZk"
      + "WXZtTzZMMlA2dEhWWENFcTJRWElYYVU9Il0sICJjaGVja3BvaW50Ijp7ImVudmVsb3BlIjoicmVrb3Iuc2lnc3RvcmUuZGV2IC0g"
      + "NDU1MDk5ODU5MDQzNzE4OTk0OFxuMjAxODU2MjQzXG5jME5JMWNlZ3U1VjRJcGwzUjU0a2dnWkRsTE9XdnVIaTF6NXU0aERRdFM4"
      + "PVxuXG7igJQgcmVrb3Iuc2lnc3RvcmUuZGV2IHdOSTlhakJFQWlCbDZIS3doYXlMNTNPdXJ1cCt5dVdRWDJWbzV0UE8vSUFVN2NZ"
      + "VkFNbjN6Z0lnTmxQTWtWdy83UFF4YkVBQWdwdnpaRTQvamZSUThpOHllRVB5aGhjL292QT1cbiJ9fSwgImNhbm9uaWNhbGl6ZWRC"
      + "b2R5IjoiZXlKaGNHbFdaWEp6YVc5dUlqb2lNQzR3TGpFaUxDSnJhVzVrSWpvaVpITnpaU0lzSW5Od1pXTWlPbnNpWlc1MlpXeHZj"
      + "R1ZJWVhOb0lqcDdJbUZzWjI5eWFYUm9iU0k2SW5Ob1lUSTFOaUlzSW5aaGJIVmxJam9pTW1VNU4yWmxZV1l6TmpVeVpqaGtNemsx"
      + "WW1OaU1URTVOVE0zTmpVeE16QmxaalExWldWaU5Ua3pNelE1TXpkaU5tTm1OVEUwTWpjM01qRmlabVUyWkNKOUxDSndZWGxzYjJG"
      + "a1NHRnphQ0k2ZXlKaGJHZHZjbWwwYUcwaU9pSnphR0V5TlRZaUxDSjJZV3gxWlNJNklqUXdNVFpqWW1NeVlXRTRObU13Wm1VeVpX"
      + "WmxaR1ptTVRsbVlqSTNNbUl3WXprd05UWmxOR0ptTURrd016aGlNRGcyWkdObU1UUTNORE15WW1SaE9URWlmU3dpYzJsbmJtRjBk"
      + "WEpsY3lJNlczc2ljMmxuYm1GMGRYSmxJam9pVFVWVlEwbEJOVlZ2T1ZVME5qaFVNV3BsUXpWTGMyc3dUQzl3YTJ4U1NrVnhSbk0y"
      + "UmpGWloxTkJZV3RrTkUxV1FXbEZRWFI0UlRWQlQwRlhaRXRqVFdVdk5XSjJUMFJXYmtrdk9VUnFOemxyZEhVdlpFdHhSSEZHZWpB"
      + "NVpUUTlJaXdpZG1WeWFXWnBaWElpT2lKTVV6QjBURk14UTFKVlpFcFVhVUpFVWxaS1ZWTlZXa3BSTUVaVlVsTXdkRXhUTUhSRGF6"
      + "RktVMVZqZVZaRlRrUlJiWGR5V2pCR00xTlZTa0phTUd4V1ZUSnJlRmxYVWt0U01teEVXa2M1VVZKclpIZFBSVkpXWWtab2FVMUdR"
      + "a2hXTW04d1pEQk9ibGRWYkV4aU1YQktaVzF2ZDFKVlJqTlVXR05MVkc1d1JsWnJNVU5VVldSQ1RWWldSbEV5YUU1VVYwMTVZa2Mx"
      + "YWsweFNqSlpNakZXWkZad1NGWnFTazVWYWxJelUwVkdXbEpHV2xKVlZWSkdaVVphTmxsV1pHdGxiVkpJVDFoc1lWVjZSbmRaYlRW"
      + "VFlrRndhbUpVUm5OWGEyUnpZVWRTU0ZaWVpFbGhSMDVQVkZkd1dtVkZNWEZUV0d4T1ZrWnNNMVJYY0U1TlJtUnZXVEExVG1Gc2JE"
      + "UlVWM0JLWlZVeFZWZFlhRTVoYXpCM1ZqSndRbEZWTVVkaE0yUkdaREZzU1VOcmRIWlhhMncyWVdwQ1JGRldSbHBUVlhSMlYydHNO"
      + "bUZxUWtWUlZrWnFVa1pHYmxGVlZuRlJibFpOVW14S2NXUXdkRWxSTW1oTFZteG9VbFpZVG5KV2JFWXhUVEJWZUZveVpHaFJWa0pa"
      + "U3pGb2IxUkVUVXRXVjNCSFdWaGtOVlV4VWxaaE1XUkZaREIwY0dOV1ZrbFBSRko2VFZWS2VGTkhhRTVVYms1WFpWVTFVRll6UWpC"
      + "T1NHUXhXa1JHVVUxSGVFbGtSVkpOWVcxR1VGRXdTbGxPU0dSdVdqRlpNbFJWUlRCU2QzQkNUVlpXYTFKSVpFWlJhVGt6VlZWV1Ft"
      + "UXdiRWxhTUZKQ1ZrVktibFJzV2tsVk1WWkdVa1ZTUWxNd1NtNWFNMHBEV2pCV1IxRnNSbXBTUlVZMlVWZGFRMW93TlZkVFJrNU9V"
      + "bFZrUlZGV1pHNVJiRkp0UTJwQmNtSnNRbGRoVmtaVFlraGFkR0o2U2xCaE1qbFhXVlY0U0ZSSGFHOWhNVUkyVVc1R1Exb3dOVmRU"
      + "UmtwR1VXdEdiVTlGVmxwU1JVcHNZVWQ0TkdJeVVrbFZibVJxWlcwNU1sUkVTbXRqUjFKSVlVUkZTMWRYYXpGaGJVbDVUVWhhYTFO"
      + "R1dqRlhWazE0WkcxT05VOVVRbXRXZWxadlZrUkdUbVJyZUhSYVNFSnJVakpuZUZkWGF6Vk5Na2w2VTI1S1lXSllhREphUkU1T1pH"
      + "MU9kRlpxUm1wTmExcHdXV3RrVm1SQmNGcGliRnAzV1d0a1VtUkhSbGhOVjJoaFRXeFdNVnBXWTNoak1VWkpVMjE0WVdKck1USlpW"
      + "V1JYWVVad1NWUllXbWxXTUZwM1dXMXdRazVWU201aU0wcERXakJXUmxGV2JGQk1NREZDVWxWS1ExRXpVblpEYlZKSlZXNWthbVZ0"
      + "T1RKVVJFNVRaRzFGZVZadVZrMWlWVnB4V2tWa2MyUnRTblZVV0ZaaFRXMTNkMWxWYUZkaFYxSlpWRzE0YW1KVk5USlpiVFZUWWtk"
      + "S2RWVllWbHBOYW13d1ZGVktXbEl3VG5Cak1HTkxVVlpHVWxGdFl6TlBTR1JDVlZWc1JsRXdhRTloYlVaSVZtMTBhMVl6YUhOVVZW"
      + "SmFVakJPY0dNd1pFSlZWa1pEV25wak5HUXdSbEpVVlZaTVVrVXdNRlJyWkVaTmF6bFlWRlJDWVZZd01IcFhWM0JxVFZGd1VGSkZN"
      + "VFpVVmxKdllWVTVWVlpVVmxwaVZrVXdWRlpTU21Wc2JIUlhWRXBQWld0RmVWUnJVa3BOUm14WVZWaGtTRm94YkV4VE0yUmFVV3RL"
      + "UWxJd1VqSmxhMFpEVVd0R1VsUldSblZXYmtKcFVqRkdia05zUm5SUFdGWm9WMFpLTWxSVlNqTlNNRTV3WXpCa1FsVldSa05hZW1N"
      + "MFpEQkdVbFpWVmtWaWJFbDRXVzB4Um1SSFNYcFVXRnByVTBaYU1WZFdWVFZXUlRGRFRVVmtSR0ZZVGtoUlZrWlNVVzFqTTA5SVkw"
      + "dFJWa1phVWxWUmVsTnRlR0ZpYXpFeVdWVmtWMkZHY0VsVVdGcHBWakJhZDFsdGNFSk9NRXB1WWpOS1Exb3dWa1pSVm14UVREQXhR"
      + "bEpWYkVOUmVrSk9VM3BLYjAxSFVrbFJibkJRWVZSb01scEZZelZqWjNCaFZucFNNVmRXWkU5TlIwWllUMWhXYW1WVVZuVlpWbWhU"
      + "WWpKU1dGTnFSbXBOYkZvMVYxUkpOV1JYVWtoV2JsWnJVWHBXY1ZscVNYZGtNa3BDVjFWMFRHUXhiRU5SYTBaSVVraGFObEZWU2tS"
      + "VlZrcHNRMnRTUjJWSE9XdFRSa296V1ROd2RtUnJkM2xhU0VKclVqSm5lRmRYYXpGaGJVbDVUVWhhYTFOR1dqRlhWazE0WkcxT05V"
      + "OVVRbXRXZWxadlZrUkdUbVJyZUhSYVNFSnJVakpuZUZkWGF6Vk5Na2w2VTI1SlMxZHRNVFJrYlZGNlZGaGFhbUpXV1hoWmVrcEhZ"
      + "VmRLU0ZaWVVscGliRnAzV1d0a1VtUkhSbGhOVjJoaFRXeFdNVnBXWTNoak1VWkpVMjE0WVdKck1USlpWV1JYWVVad1NWUllXbWxX"
      + "TUZwM1dXMXdRazVCY0VOYU1qbDVVVzFrUmxKVlJscFVlVGxPVVZWV1RGRnJUblpVVlhSRlZGUlNUMUl3VlhsVU1XUk9UVVp3V0ZS"
      + "VVRscGhiVTE0VkRCU1RtVnJNVlZoUjJ4UVZrWlZNVmRYTVZKT1JURlZVMWh3V21KV2EzbERhelUyVVZSS1QxSkZhM2RYVm1SU1pE"
      + "Qm9VbGRWZEV4a01XeERVV3RHU0ZKSVdqWlJWVXBFWkRGR1VWSkZSWGhpYlVaWlZXMDVhMVl3YkRCWlZXTTFaVzFTU0ZadGRFNVNS"
      + "VlpJVVRKc2VsSXdSbEpWVlVsTFducGpOR1F3UmxKa01GWktaRE5rYjFsVmFGTk5SMDVKVkZSYVRXVlViSFZaVm1oVFlqSlNXRk5Z"
      + "VmxwTmFtd3dWRVJPVTAxWFNuUlNXRkpwVFRBeE1scEZhRmRrVm14V1QxWlNUbEpIWkVoUk1teDZVbmR3UWxWV1JrTmFlbU0wWkRC"
      + "R1VrMUZWa3hhTTJSMlZGaHdiazFHYkZWWFZGWmFaV3hLYzFkWWNHdGhWVFUyVmxSU1RtVnJNVFJVTUdSS1RsVTFWV0pIYkdGU1Iy"
      + "UTBWRmR3VDJGV2NIRlhWRTVPVWtacmQwTnJNWEZWYldoaFVrVkdiVkZ0WkhaamEwcHVVbFZXUWxkVk9IWlVWVVpHVkRCS1ExSlZN"
      + "VVZOTUhCelYyMDFUbVJ0UmtoV2JXaGhVMFV4TWxsc1pFZGpSMHB4VVZkR1Exb3lPWGxSYldSR1VsVkdXbFI1T0V0VVZVWkdWVVZL"
      + "UW1Rd01VUmhhMVl6VkZkd2NtVlZOVlZSV0dST1ZrVXhNMU15WkZwVE1IUXpWMVZLUTFGVlpFVmtibkJDVVd0V1FsVlhUa1ZSYmtK"
      + "MldrVm9VMlF5VGpaaU0xcE5UVzFTZDFwRlpHOU5VWEJhWVZSV2NWbHFTWGRrYlZKSlZtNVdXbFY2UmpKWk0zQkNWMnRLYm1JelNr"
      + "TmFNRlpHVVZac1VFd3dNVUpTVmtwRFVWaE9UbEV4VWtwbFZURTJXVE53VG1WdGMzbFVhMUpEWVRCS2JtSXpTa05hTUZaR1EydEdX"
      + "bFI1T1U1UlZWWlVVV3RhV2xSV1draGhSRUpyVTBWS05sUXlhelJrYkc5NVlrUkNhRk5HV25CVVJ6RlBaRzFLVkU5VVFtdFdlbFp2"
      + "VkVaak5XVnJkM3BWYWtacFlsVmFVVlpZYXpSa1ZtOTVZa1JCUzFsVmFGZGhWWGQ2V2toYWFtSllVblJaYTJNMVRUSk9OVTlYYkd0"
      + "V01uaDZWMnROZUdGWFNYbE9XRUpyVW5wb01WcFdZM2hqTVVaSlUyMTRZV0pyTVRKWlZXUlhZVVp3U1ZSWVdtbFdNRnAzV1cxd1Fr"
      + "NUJjRU5hTWpsNVVXMWtSbEpWUmxwVWVUbE9VVlZXVlZGclRuWlVWWFJGVkZSU1QxSXdWWGxVTVdST1RVWndXRlJVVGxwaGJVMTRW"
      + "REJTVG1Wck1WVmhSMnhRVmtaVk1WZFhNVkpPUlRGVlUxaHdXbUpXYTNsRGF6VTJVVlJLVDFKRmEzZFhWbVJTWkRCa1FsZFZkRXhr"
      + "TVd4RFVXdEdTRkpJV2paUlZVcEhVVlpHVEZKRlJtOWxiR3Q1WVVkNFlWTkdXbnBYYkZKRFZtdEtibUl6U2tOYU1GWkdVVlpzVUV3"
      + "d01VSlNWbGxMVVd0V2FsUldTbGhoUkVKclUwVktObFF5YXpSa2JHOTVZa1JDYUZOR1duQlVSekZQWkcxS1ZFOVVRbXRXZWxadlZF"
      + "WmpOV1ZyZDNwVmFrWnBZbFZhVVZaWWF6VmhSbXQ2Vlc1Q2FVMXFWalpVUkU1TFRWRndhV0pyTVRKVWJGSkdaREF4TmxOWWJFNVNS"
      + "VlY2Vkcxd2JtUnNiRmxWYWtKaFZucEdNMXBGYUU1a2F6RlZVVlprUTFveU9YbFJiV1JHVWxWR1dsUjVPVTVSVlZaWVVXdEdibFJW"
      + "U25WUmFrWmFZbGhvZDBOc2JEWlJWRTVEV2pJNWVWRnRaRVpTVlVaYVZIazVUbEZWVmxwUmEwNXlWRlZ2ZWxOdGVHcFNlbWN5V2tW"
      + "b1YyUldiRlJOV0ZwcVpWUnJkMXBHWXpGaFJsRjRWRlJhYW1KV1duUlVNalZMWWtad2RWUllXVXRaVldSWFlVWndTVlJZV21sV01G"
      + "cDNXVzF3UkZGdGJHNVhWWFJNWkRGc1ExRnJSa2xXTWxaU1UxVldRbG94U1RSUmEyaDJVVmRXUWxGcVNrSlVha0UxVkZWa2VWSXph"
      + "RFJTV0d4YVpVZDBiRk5GY0hOaVozQlBaREIwY0ZVeWR6Sk9SRTV4WlZoUmRrNUhWa3haTWpsQ1pHdDBiRTVyT1VKUlZVWkRZak5C"
      + "TVU5WFducE9SVVpDVVZaR1JWRlZWbXBrTVVwU1UxZG9RbFJxU25OWmEydDZUMFJzY0Uwd2NGTlZWVXA0UTJwQ1NsWlVWVFZSVmxK"
      + "eFltMW9iRTVIUmxwVmEwb3pVMFprVUZGVVFtbGxSa3BXV1c1d1FtRlZSa05OYkhCVVVucFNSMU5IWkhOVk1HUlBWVlZzYUdGck9Y"
      + "QlhiRVl5Vmxoa1Qxb3daSE5OVjNNeFZsVnJTMVpUZEdGa1NHaERZbTVrYkdGclJreFJiV1J1WTFkb2NtRnJPVkZWVmtaRlVWaGtU"
      + "Mkl3UmtWUmJYaENZV3RLV1U1dE9XMVdSa3AyVmxST2FGUkdiSGxQVlhnMVVucGthR05VVWtwWlZrNUdaVmhDYWt4M2NFcGphMDV1"
      + "VWpOYVZsUjZhR2hoV0ZaNVpFWkZkMlJYT1VKa1ZVcFVWRVJDZDBzelJreGFWV3h6VjBad1RtSXdUazVWVlZKV1dsZEtSMU5XV2xw"
      + "WGJtUkpXVEJLY2xaSWFFNVRhMW8wV1ZSS2FGSXlZelJEYTJoMVRuazVVbHBWVG5KT1ZHeHZUbXBXY0dKVE9YSlJhVGd4VWpCR1Vs"
      + "TlZUakJrUlRGVVZXcE9jR0V3U21sV1JGb3lWbFF3UzB4VE1IUk1VekZHVkd0UloxRXdWbE5XUld4SFUxVk9RbFpGVlhSTVV6QjBU"
      + "RkZ2UFNKOVhYMTkifV0sICJ0aW1lc3RhbXBWZXJpZmljYXRpb25EYXRhIjp7InJmYzMxNjFUaW1lc3RhbXBzIjpbeyJzaWduZWRU"
      + "aW1lc3RhbXAiOiJNSUlDeVRBREFnRUFNSUlDd0FZSktvWklodmNOQVFjQ29JSUNzVENDQXEwQ0FRTXhEVEFMQmdsZ2hrZ0JaUU1F"
      + "QWdFd2diY0dDeXFHU0liM0RRRUpFQUVFb0lHbkJJR2tNSUdoQWdFQkJna3JCZ0VFQVlPL01BSXdNVEFOQmdsZ2hrZ0JaUU1FQWdF"
      + "RkFBUWdKdVZZMjVtNWlaYmQ4eHJkY3hqN0pQeVlYTGdiYnVoVTVhUVJrT1ROZHlzQ0ZGSzZ2RFl3NllDbUpyaUFDWldtK3dQbGd1"
      + "Uy9HQTh5TURJMk1USXlNakUyTURJek5Gb3dBd0lCQWFBeXBEQXdMakVWTUJNR0ExVUVDaE1NYzJsbmMzUnZjbVV1WkdWMk1SVXdF"
      + "d1lEVlFRREV3eHphV2R6ZEc5eVpTMTBjMkdnQURHQ0Fkc3dnZ0hYQWdFQk1GRXdPVEVWTUJNR0ExVUVDaE1NYzJsbmMzUnZjbVV1"
      + "WkdWMk1TQXdIZ1lEVlFRREV4ZHphV2R6ZEc5eVpTMTBjMkV0YzJWc1puTnBaMjVsWkFJVU9oTlVMd3lRWWU2OHdVTXZ5NHFPaXlv"
      + "aml3d3dDd1lKWUlaSUFXVURCQUlCb0lIOE1Cb0dDU3FHU0liM0RRRUpBekVOQmdzcWhraUc5dzBCQ1JBQkJEQWNCZ2txaGtpRzl3"
      + "MEJDUVV4RHhjTk1qWXhNakl5TVRZd01qTTBXakF2QmdrcWhraUc5dzBCQ1FReElnUWdtNzAxSGFjTXpVUTl2ME11eTdOODJUZTdo"
      + "ZVlvOG9zcFVuWUNZOXQxZUJVd2dZNEdDeXFHU0liM0RRRUpFQUl2TVg4d2ZUQjdNSGtFSUlYNUo3d0hxMkxLdzdSRFZzRU8vSUd5"
      + "eG9nLzJucTU1dGh3MmRFNnpRVzNNRlV3UGFRN01Ea3hGVEFUQmdOVkJBb1RESE5wWjNOMGIzSmxMbVJsZGpFZ01CNEdBMVVFQXhN"
      + "WGMybG5jM1J2Y21VdGRITmhMWE5sYkdaemFXZHVaV1FDRkRvVFZDOE1rR0h1dk1GREw4dUtqb3NxSTRzTU1Bb0dDQ3FHU000OUJB"
      + "TUNCR2N3WlFJeEFQODVtRUk0ZC9YTTRJSk1sSnpxTXdCNjhaY29wZEJaSHR2N0NlWk94KzlUU3pzL0d6YTBsMlB5UWVsdkFPSUp1"
      + "d0l3VkN5V3M4WVA4ZHRCOXA1bTltVkRCT3BFZnlUdFMxNTBZZ0xZTVhkaUZwOEF1RTlGV2F6dHVkNExYYXpoM1hvdiJ9XX19LCAi"
      + "ZHNzZUVudmVsb3BlIjp7InBheWxvYWQiOiJleUpmZEhsd1pTSTZJbWgwZEhCek9pOHZhVzR0ZEc5MGJ5NXBieTlUZEdGMFpXMWxi"
      + "blF2ZGpFaUxDQWljM1ZpYW1WamRDSTZXM3NpWkdsblpYTjBJanA3SW5Ob1lUSTFOaUk2SWprM01HWTFNRGt6WXprMlkySmhPV0Zs"
      + "WW1WbFlqY3hOR1E1WmpBNU1UazJNemd6TTJaa01ETTJZVEF6WXpSaU56STJNVGRrTm1ZNU16RTJaakV6TlRRaWZTd2dJbUZ1Ym05"
      + "MFlYUnBiMjV6SWpwN2ZYMWRMQ0FpY0hKbFpHbGpZWFJsVkhsd1pTSTZJbWgwZEhCek9pOHZjMmxuYzNSdmNtVXVaR1YyTDJOdmMy"
      + "bG5iaTl6YVdkdUwzWXhJaXdnSW5CeVpXUnBZMkYwWlNJNmUzMTkiLCAicGF5bG9hZFR5cGUiOiJhcHBsaWNhdGlvbi92bmQuaW4t"
      + "dG90bytqc29uIiwgInNpZ25hdHVyZXMiOlt7InNpZyI6Ik1FVUNJQTVVbzlVNDY4VDFqZUM1S3NrMEwvcGtsUkpFcUZzNkYxWWdT"
      + "QWFrZDRNVkFpRUF0eEU1QU9BV2RLY01lLzVidk9EVm5JLzlEajc5a3R1L2RLcURxRnowOWU0PSJ9XX19"

    private static let keylessDigest =
      "sha256:970f5093c96cba9aebeeb714d9f091963833fd036a03c4b72617d6f9316f1354"
    private static let keylessIssuer = "https://token.actions.githubusercontent.com"
    private static let keylessIdentity =
      #"^https://github\.com/tuna-os/tunaOS/\.github/workflows/[^@]+@refs/heads/main$"#
    private static let legacyDigest =
      "sha256:48edb7654b72b370d5d4d9e50e965903a0958539015083538076b196bb82fb99"
    private static let legacyPayload = #"""
      {"critical":{"identity":{"docker-reference":"ghcr.io/ublue-os/bluefin"},"image":{"docker-manifest-digest":"sha256:48edb7654b72b370d5d4d9e50e965903a0958539015083538076b196bb82fb99"},"type":"cosign container image signature"},"optional":null}
      """#
    private static let legacySignature =
      "MEYCIQD6KdqnOZwEIfKd2xGjdh9ZKftC/mMnR+9/MBLYCQL0NgIhAITqm4B7b5CmUKELAKCqj+4bMMpITYzGZJrO0cXZuVFm"
    private static let legacyBundle = #"""
      {"SignedEntryTimestamp":"MEUCIQC5IuiAKBugtecHTOl5H+Qju8G+L0/50MFxbLZhH75WVAIgF3eZNETA0twnDzmsECsNoEpmvmTTAt/SSLPvRVXA058=","Payload":{"body":"eyJhcGlWZXJzaW9uIjoiMC4wLjEiLCJraW5kIjoiaGFzaGVkcmVrb3JkIiwic3BlYyI6eyJkYXRhIjp7Imhhc2giOnsiYWxnb3JpdGhtIjoic2hhMjU2IiwidmFsdWUiOiIyMTlmNzk2NzQyZGNmYjVhNWVlODgxOGY0ODE2YWNhMzE5NzY5NGI2OTBjZTFkZGU3ODA4MTM5OTE4MjlhNWU3In19LCJzaWduYXR1cmUiOnsiY29udGVudCI6Ik1FWUNJUUQ2S2Rxbk9ad0VJZktkMnhHamRoOVpLZnRDL21NblIrOS9NQkxZQ1FMME5nSWhBSVRxbTRCN2I1Q21VS0VMQUtDcWorNGJNTXBJVFl6R1pKck8wY1hadVZGbSIsInB1YmxpY0tleSI6eyJjb250ZW50IjoiTFMwdExTMUNSVWRKVGlCUVZVSk1TVU1nUzBWWkxTMHRMUzBLVFVacmQwVjNXVWhMYjFwSmVtb3dRMEZSV1VsTGIxcEplbW93UkVGUlkwUlJaMEZGU0V4U2NFSm1VRkpaYVUxc09YZGlOM00yWm5nME4xQjZlazVYZFFvemVubEtaMWhvVjBWMmVHOVBaM2QyT1VOd2QycGlkbFYzVWpseFNIaE9UVmRyU21oMVIwVTJZMnBFUVRKb2NIa3hTVFpPWWtFck1qUlJQVDBLTFMwdExTMUZUa1FnVUZWQ1RFbERJRXRGV1MwdExTMHRDZz09In19fX0=","integratedTime":1798508469,"logIndex":4617140180,"logID":"c0d23d6ad406973f9559f3ba2d1ca01f84147d8ffc5b8445c224f98b9591801d"}}
      """#
    private static let legacyPublicKey =
      "-----BEGIN PUBLIC KEY-----\n"
      + "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEHLRpBfPRYiMl9wb7s6fx47PzzNWu\n"
      + "3zyJgXhWEvxoOgwv9CpwjbvUwR9qHxNMWkJhuGE6cjDA2hpy1I6NbA+24Q==\n"
      + "-----END PUBLIC KEY-----\n"

    private func keylessPolicy() -> SigstoreCosignPolicy {
      SigstoreCosignPolicy(
        kind: .keyless(issuer: Self.keylessIssuer, identityRegexp: Self.keylessIdentity))
    }

    func testVerifiesRealKeylessSigstoreBundle() throws {
      let data = try XCTUnwrap(Data(base64Encoded: Self.keylessBundleBase64))
      try SigstoreCosignVerifier.verifyBundle(
        data: data, targetDigest: Self.keylessDigest, policy: keylessPolicy())
    }

    func testRejectsTamperedBundleSignatureDigestAndIdentity() throws {
      let data = try XCTUnwrap(Data(base64Encoded: Self.keylessBundleBase64))
      var object = try XCTUnwrap(
        JSONSerialization.jsonObject(with: data) as? [String: Any])
      var envelope = try XCTUnwrap(object["dsseEnvelope"] as? [String: Any])
      var signatures = try XCTUnwrap(envelope["signatures"] as? [[String: Any]])
      var signatureText = try XCTUnwrap(signatures[0]["sig"] as? String)
      var signature = try XCTUnwrap(Data(base64Encoded: signatureText))
      signature[signature.count - 1] ^= 0x01
      signatureText = signature.base64EncodedString()
      signatures[0]["sig"] = signatureText
      envelope["signatures"] = signatures
      object["dsseEnvelope"] = envelope
      let tampered = try JSONSerialization.data(withJSONObject: object)
      XCTAssertThrowsError(
        try SigstoreCosignVerifier.verifyBundle(
          data: tampered, targetDigest: Self.keylessDigest, policy: keylessPolicy())
      ) { error in
        XCTAssertEqual(error as? SigstoreVerificationError, .signatureInvalid)
      }

      XCTAssertThrowsError(
        try SigstoreCosignVerifier.verifyBundle(
          data: data,
          targetDigest:
            "sha256:0000000000000000000000000000000000000000000000000000000000000000",
          policy: keylessPolicy()))
      XCTAssertThrowsError(
        try SigstoreCosignVerifier.verifyBundle(
          data: data, targetDigest: Self.keylessDigest,
          policy: SigstoreCosignPolicy(
            kind: .keyless(
              issuer: Self.keylessIssuer,
              identityRegexp:
                #"^https://github\.com/tuna-os/tunaOS/\.github/workflows/other\.yml@refs/heads/main$"#
            ))))
      XCTAssertThrowsError(
        try SigstoreCosignVerifier.verifyBundle(
          data: data, targetDigest: Self.keylessDigest,
          policy: SigstoreCosignPolicy(
            kind: .keyless(
              issuer: "https://accounts.example.com", identityRegexp: Self.keylessIdentity))))
    }

    func testVerifiesClassicKeySignatureAndRekorBundle() throws {
      let payload = Data(Self.legacyPayload.utf8)
      try SigstoreCosignVerifier.verifyLegacySimpleSigning(
        payload: payload,
        signatureBase64: Self.legacySignature,
        certificatePEM: nil,
        legacyBundleAnnotation: Self.legacyBundle,
        targetDigest: Self.legacyDigest,
        policy: SigstoreCosignPolicy(
          kind: .publicKey(
            url:
              "https://raw.githubusercontent.com/ublue-os/bluefin/0123456789abcdef0123456789abcdef01234567/cosign.pub"
          )),
        publicKeyPEM: Data(Self.legacyPublicKey.utf8))

      var tampered = payload
      tampered[tampered.count - 2] = UInt8(ascii: "X")
      XCTAssertThrowsError(
        try SigstoreCosignVerifier.verifyLegacySimpleSigning(
          payload: tampered,
          signatureBase64: Self.legacySignature,
          certificatePEM: nil,
          legacyBundleAnnotation: Self.legacyBundle,
          targetDigest: Self.legacyDigest,
          policy: SigstoreCosignPolicy(
            kind: .publicKey(
              url:
                "https://raw.githubusercontent.com/ublue-os/bluefin/0123456789abcdef0123456789abcdef01234567/cosign.pub"
            )),
          publicKeyPEM: Data(Self.legacyPublicKey.utf8)))
    }

    func testPreparationRequiresOptInOnlyWithoutCosignPolicy() throws {
      let digest = "sha256:" + String(repeating: "a", count: 64)
      let verifiedPlan = try BootcInstallPlan(
        entryId: "test",
        sourceRepository: "tuna-os/tunaOS",
        targetImageRef: "ghcr.io/tuna-os/bonito@\(digest)",
        targetDigest: digest,
        backend: "ostree",
        appleSiliconSupport: .asahi,
        cosignIssuer: Self.keylessIssuer,
        cosignIdentityRegexp: Self.keylessIdentity)
      XCTAssertNoThrow(
        try BootablesCLI.requirePreparationPolicy(
          plan: verifiedPlan, allowUnverifiedImage: false, prepareDir: "/tmp/out"))
      let customPlan = try BootcInstallPlan(
        entryId: "custom",
        targetImageRef: "ghcr.io/tuna-os/bonito@\(digest)",
        targetDigest: digest,
        backend: "composefs",
        appleSiliconSupport: .asahi,
        experimental: true)
      XCTAssertThrowsError(
        try BootablesCLI.requirePreparationPolicy(
          plan: customPlan, allowUnverifiedImage: false, prepareDir: "/tmp/out"))
      XCTAssertNoThrow(
        try BootablesCLI.requirePreparationPolicy(
          plan: customPlan, allowUnverifiedImage: true, prepareDir: "/tmp/out"))
    }
  }
#endif
