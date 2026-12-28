import { Button as ButtonPrimitive } from "@base-ui/react/button"
import { cva, type VariantProps } from "class-variance-authority"
import { cn } from "cn"

const buttonVariants = cva(
  "group/button shrink-0 [&_svg]:pointer-events-none [&_svg]:shrink-0",
  {
    variants: {
      variant: {
        default: "work-button work-primary",
        outline: "work-button work-outline",
        secondary: "work-button work-outline",
        destructive: "work-button work-danger",
        link: "work-inline-link",
      },
      size: {
        default: null,
        xs: "text-xs",
        sm: "text-sm",
        lg: "text-base",
        icon: "work-icon-button",
        "icon-xs": "work-icon-button",
        "icon-sm": "work-icon-button",
        "icon-lg": "work-icon-button",
      },
    },
    defaultVariants: {
      variant: "default",
      size: "default",
    },
  }
)

function Button({
  className,
  variant = "default",
  size = "default",
  ...props
}: ButtonPrimitive.Props & VariantProps<typeof buttonVariants>) {
  return (
    <ButtonPrimitive
      data-slot="button"
      className={cn(buttonVariants({ variant, size, className }))}
      {...props}
    />
  )
}

export { Button, buttonVariants }
